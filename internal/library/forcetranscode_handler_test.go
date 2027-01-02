package library

import (
	"bytes"
	"encoding/json"
	"log/slog"
	"net/http"
	"strings"
	"testing"

	"github.com/Einlanzerous/argosy/internal/transcode"
)

// copyableTechnical is H.264/AAC in Matroska: the source every client copies.
const copyableTechnical = `{"streams":[
	{"index":0,"codec_type":"video","codec_name":"h264","height":1080,"pix_fmt":"yuv420p"},
	{"index":1,"codec_type":"audio","codec_name":"aac"}
]}`

// TestStartTranscodeForceTranscode is the ARGY-355 contract: forceTranscode
// turns a source that would be copied into a re-encode, and only a true does.
// Absent, false and null all leave the copy in place.
func TestStartTranscodeForceTranscode(t *testing.T) {
	for _, tc := range []struct {
		name, body string
		wantMethod string
		wantLogged string
	}{
		{"true", `{"forceTranscode":true}`, transcode.MethodTranscode, "forceTranscode=true"},
		{"absent", `{}`, transcode.MethodRemux, "forceTranscode=false"},
		{"false", `{"forceTranscode":false}`, transcode.MethodRemux, "forceTranscode=false"},
		{"null", `{"forceTranscode":null}`, transcode.MethodRemux, "forceTranscode=false"},
		{"empty body", ``, transcode.MethodRemux, "forceTranscode=false"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h, be, itemID := transcodeFixture(t, copyableTechnical)
			var logs bytes.Buffer
			h.logger = slog.New(slog.NewTextHandler(&logs, nil))

			rec := postTranscode(t, h, itemID, tc.body)
			if rec.Code != http.StatusAccepted {
				t.Fatalf("status = %d, want 202 (body %s)", rec.Code, rec.Body.String())
			}
			var sess struct {
				Method string `json:"method"`
			}
			if err := json.Unmarshal(rec.Body.Bytes(), &sess); err != nil {
				t.Fatalf("decode session: %v", err)
			}
			if sess.Method != tc.wantMethod {
				t.Errorf("session method = %q, want %q", sess.Method, tc.wantMethod)
			}
			if spec := be.await(t); spec.Method != tc.wantMethod {
				t.Errorf("spec method = %q, want %q", spec.Method, tc.wantMethod)
			}
			line := logs.String()
			if !strings.Contains(line, "transcode decision") || !strings.Contains(line, tc.wantLogged) {
				t.Errorf("decision line = %q, want it to carry %s", line, tc.wantLogged)
			}
		})
	}
}

// TestStartTranscodeForcedSessionIsNotTheRemux: a forced start at the same
// offset must be its own session. Joining the copy would hand the client the
// stream it has just said it cannot buffer.
func TestStartTranscodeForcedSessionIsNotTheRemux(t *testing.T) {
	h, _, itemID := transcodeFixture(t, copyableTechnical)

	id := func(body string) string {
		rec := postTranscode(t, h, itemID, body)
		if rec.Code != http.StatusAccepted {
			t.Fatalf("status = %d, want 202 (body %s)", rec.Code, rec.Body.String())
		}
		var sess struct {
			ID string `json:"id"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &sess); err != nil {
			t.Fatalf("decode session: %v", err)
		}
		return sess.ID
	}
	remux := id(`{"startAt":516.3}`)
	forced := id(`{"startAt":516.3,"forceTranscode":true}`)
	if remux == forced {
		t.Errorf("forced start joined the remux session %s", remux)
	}
}
