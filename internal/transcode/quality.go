package transcode

// Quality is a viewer-chosen quality level (ARGY-235). The zero value is auto:
// the decision engine and the bitrate ladder behave exactly as they did before
// levels existed. Medium and Low are requests to serve less data than the
// source: each forces a re-encode to one capped H.264 rung, whatever the source
// is and whatever the client says about HEVC.
type Quality string

// Quality levels. QualityAuto is the zero value's meaning too: an empty Quality
// and "auto" are the same thing.
const (
	QualityAuto   Quality = "auto"
	QualityMedium Quality = "medium"
	QualityLow    Quality = "low"
)

// ParseQuality reads a level's wire name. It accepts exactly "auto", "medium"
// and "low" — no case folding, no trimming — and reports false for anything
// else, including the empty string (an absent field is the caller's business).
func ParseQuality(s string) (Quality, bool) {
	switch q := Quality(s); q {
	case QualityAuto, QualityMedium, QualityLow:
		return q, true
	}
	return QualityAuto, false
}

// IsLevel reports whether q forces a capped single-rung transcode.
func (q Quality) IsLevel() bool { return q == QualityMedium || q == QualityLow }

// lowRung is Low's row: 360p at 700k, VBV-capped. It exists only on request;
// it is deliberately not a ladder step, so auto's ladders are unchanged.
var lowRung = rung{360, "700k", "750k", "1400k"}

const (
	lowAudioBitrate = "64k"
	mediumHeight    = 720
)

// levelRung resolves a level's one rung for a source of the given height (0 =
// unknown). Hints never reach it: a level names what it serves.
//
// Medium is the 720p step of today's H.264 ladder, so a smaller source gets
// what the ladder already gives it (480 for a source between 480 and 720, its
// own height below that). Low is 360p, or the source's own height at the same
// caps when the source is shorter. The height is rounded down to even: the scale
// filter is scale=-2:<h>, which evens only the width, and libx264 refuses an
// odd height.
func levelRung(sourceHeight int, q Quality) rung {
	var r rung
	switch q {
	case QualityLow:
		r = lowRung
		if sourceHeight > 0 && sourceHeight < r.height {
			r.height = sourceHeight
		}
	default:
		r = boundedRungs(sourceHeight, CodecH264, 0, mediumHeight)[0]
	}
	r.height &^= 1
	return r
}

// resolveRungs is the one place a request's rung set is decided: the buildArgs
// path, PlannedRungs and the hardware→software fallback all go through it. At
// auto it is boundedRungs as it always was; a level is its single rung and the
// hints and codec are ignored.
func resolveRungs(sourceHeight int, codec string, minHeight, maxHeight int, q Quality) []rung {
	if q.IsLevel() {
		return []rung{levelRung(sourceHeight, q)}
	}
	return boundedRungs(sourceHeight, codec, minHeight, maxHeight)
}

// audioBitrateFor is the AAC bitrate of a re-encode: 64k at Low, the usual 128k
// otherwise.
func audioBitrateFor(q Quality) string {
	if q == QualityLow {
		return lowAudioBitrate
	}
	return audioBitrate
}

// qualityKey is the session-key component for a level; empty at auto so an
// auto key stays byte-identical to the one before levels existed (ARGY-239).
func qualityKey(q Quality) string {
	if !q.IsLevel() {
		return ""
	}
	return "|q=" + string(q)
}
