package library

import (
	"math"
	"net/http"
	"strconv"
	"time"

	"github.com/Einlanzerous/argosy/internal/api"
	"github.com/Einlanzerous/argosy/internal/auth"
	"github.com/Einlanzerous/argosy/internal/httpx"
)

// maxStallMs bounds a reported stall. A client that was backgrounded mid-stall
// can report days; past a day it is a bug, not a stall, and is refused rather
// than logged as if it were real.
const maxStallMs = 24 * 60 * 60 * 1000

const (
	// maxEventAge is how far back a client-supplied occurredAt is believed. The
	// phone's queue drops entries at the same age, so anything older is a bad
	// clock or a replay, not a late report.
	maxEventAge = 7 * 24 * time.Hour
	// maxEventSkew is how far ahead of the server's clock a client may claim an
	// event happened before its clock is judged wrong.
	maxEventSkew = 5 * time.Minute
)

// reportPlaybackEvent logs one client-side playback event (ARGY-313).
//
// The server cannot see a rebuffer from the progress heartbeat, which fires on
// a timer whatever the player is doing, so the player reports each stall and
// this writes it to the log. Nothing is stored, and the resume position, the
// presence registry and the Beacon are untouched: an event is an observation,
// not a state change.
//
// Since ARGY-331 the phone queues events it could not send and resends them
// later, so two optional fields keep that honest: eventId makes a resend
// idempotent (a repeat from the same account is answered 204 and not logged),
// and occurredAt carries the original time. The client's clock is untrusted:
// the log always carries the server's receive time (the line's own timestamp)
// and, when occurredAt is plausible, the event's own as event_at; an implausible
// one is ignored and flagged. Older clients send neither field and behave as
// before.
//
// The line carries ids and numbers only — never a title or a file path. The
// account is shortened the way the request log shortens it, and the device is
// named the same way, so a stall greps against the request lines around it.
func (h *handlers) reportPlaybackEvent(w http.ResponseWriter, r *http.Request) {
	var body api.PlaybackEvent
	if !decodeJSON(w, r, &body) {
		return
	}
	if body.Kind != api.Stall {
		httpx.Error(w, http.StatusBadRequest, "unknown event kind")
		return
	}
	switch body.Cause {
	case api.Seek, api.Resume, api.Play:
	default:
		httpx.Error(w, http.StatusBadRequest, "unknown stall cause")
		return
	}
	pos := float64(body.PositionSeconds)
	if math.IsNaN(pos) || math.IsInf(pos, 0) || pos < 0 {
		httpx.Error(w, http.StatusBadRequest, "positionSeconds is out of range")
		return
	}
	if body.DurationMs < 0 || body.DurationMs > maxStallMs {
		httpx.Error(w, http.StatusBadRequest, "durationMs is out of range")
		return
	}
	ahead := -1.0
	if body.BufferedAheadSeconds != nil {
		ahead = float64(*body.BufferedAheadSeconds)
		if math.IsNaN(ahead) || math.IsInf(ahead, 0) || ahead < 0 {
			httpx.Error(w, http.StatusBadRequest, "bufferedAheadSeconds is out of range")
			return
		}
	}
	if body.Delivery != nil {
		switch *body.Delivery {
		case api.PlaybackEventDeliveryDirect, api.PlaybackEventDeliveryRemux, api.PlaybackEventDeliveryTranscode:
		default:
			httpx.Error(w, http.StatusBadRequest, "unknown delivery")
			return
		}
	}
	// The session id is client-supplied text that lands in a log line, so it
	// has to look like an id: short and free of anything that could forge a
	// field or a second line.
	sessionID := "-"
	if body.SessionId != nil && *body.SessionId != "" {
		if !plausibleID(*body.SessionId) {
			httpx.Error(w, http.StatusBadRequest, "sessionId is malformed")
			return
		}
		sessionID = *body.SessionId
	}

	eventID := ""
	if body.EventId != nil && *body.EventId != "" {
		if !plausibleID(*body.EventId) {
			httpx.Error(w, http.StatusBadRequest, "eventId is malformed")
			return
		}
		eventID = *body.EventId
	}
	network := "-"
	if body.Network != nil {
		if !body.Network.Valid() {
			httpx.Error(w, http.StatusBadRequest, "unknown network")
			return
		}
		network = string(*body.Network)
	}

	itemID := r.PathValue("itemId")
	ok, err := h.store.itemInAccount(r.Context(), catalogOf(r), itemID)
	if err != nil {
		h.fail(w, err)
		return
	}
	if !ok {
		httpx.Error(w, http.StatusNotFound, "not found")
		return
	}

	accountID, _, _ := auth.TraceFromContext(r.Context()).Identity()

	// Dedupe after every check that can refuse the event, so a rejected request
	// does not use up its id, and before the log line.
	received := time.Now()
	if eventID != "" && !h.playbackDedupe.firstSeen(accountID+"/"+eventID, received) {
		w.WriteHeader(http.StatusNoContent)
		return
	}
	eventAt, late := "-", "-"
	if body.OccurredAt != nil {
		at := body.OccurredAt.UTC()
		switch age := received.Sub(at); {
		case age < -maxEventSkew:
			eventAt = "future"
		case age > maxEventAge:
			eventAt = "stale"
		default:
			eventAt = at.Format(time.RFC3339)
			late = strconv.FormatFloat(max(age, 0).Seconds(), 'f', 0, 64)
		}
	}
	account := "-"
	if accountID != "" {
		account = accountID[:min(8, len(accountID))]
	}
	aheadField := "-"
	if ahead >= 0 {
		aheadField = strconv.FormatFloat(ahead, 'f', 1, 64)
	}
	delivery := "-"
	if body.Delivery != nil {
		delivery = string(*body.Delivery)
	}
	recovered := body.Recovered != nil && *body.Recovered
	// A recovered stall was cut short by definition; "ended=true recovered=true"
	// would read as a contradiction in the log.
	ended := (body.Ended == nil || *body.Ended) && !recovered

	h.logger.Info("playback stall",
		"req", w.Header().Get("X-Request-Id"),
		"device", auth.DeviceLabel(r.Context()),
		"account", account,
		"item", itemID,
		"session", sessionID,
		"cause", string(body.Cause),
		"dur_ms", body.DurationMs,
		"ended", ended,
		"recovered", recovered,
		"pos", strconv.FormatFloat(pos, 'f', 1, 64),
		"ahead_s", aheadField,
		"delivery", delivery,
		"net", network,
		"event_at", eventAt,
		"late_s", late,
	)
	w.WriteHeader(http.StatusNoContent)
}

// plausibleID reports whether s could be a transcode session id: short, and
// only characters an id is made of.
func plausibleID(s string) bool {
	if len(s) == 0 || len(s) > 64 {
		return false
	}
	for _, c := range s {
		switch {
		case c >= '0' && c <= '9', c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c == '-', c == '_':
		default:
			return false
		}
	}
	return true
}
