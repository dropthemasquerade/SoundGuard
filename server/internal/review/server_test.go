package review

import (
	"bytes"
	"compress/zlib"
	"context"
	"encoding/json"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"sync"
	"testing"
	"time"
)

type scriptedAI struct {
	mu    sync.Mutex
	calls int
	match *bool
	conf  float64
	err   error
}

func (s *scriptedAI) Review(context.Context, Clip) (*bool, float64, string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.calls++
	return s.match, s.conf, "scripted", s.err
}

func TestUploadMatchMirrorAndDownload(t *testing.T) {
	yes := true
	ai := &scriptedAI{match: &yes, conf: 0.82}
	mirror := &recordingMirror{}
	srv := newTestServer(t, ai, mirror)
	body := zlibBytes(t, []byte("RIFF\x04\x00\x00\x00WAVE"))
	res := postClip(t, srv, clipMeta("phone", "11111111-1111-1111-1111-111111111111"), body)
	if res.Code != http.StatusOK {
		t.Fatalf("upload %d %s", res.Code, res.Body.String())
	}
	got := reviews(t, srv, "phone")
	if len(got) != 1 || got[0].Status != "alarm" || got[0].RemoteID != "remote-1" {
		t.Fatalf("review %+v", got)
	}
	if mirror.body[0] != 0x78 {
		t.Fatalf("mirrored bytes were not zlib")
	}
	down := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/v1/clips/"+got[0].ID, nil)
	srv.ServeHTTP(down, req)
	if down.Code != http.StatusOK || !bytes.Equal(down.Body.Bytes(), body) {
		t.Fatalf("download %d %d bytes", down.Code, down.Body.Len())
	}
	again := postClip(t, srv, clipMeta("phone", "11111111-1111-1111-1111-111111111111"), body)
	if again.Code != http.StatusOK {
		t.Fatal(again.Body.String())
	}
	if ai.calls != 1 {
		t.Fatalf("reupload analyzed %d times", ai.calls)
	}
}

func TestRejectAndDeadline(t *testing.T) {
	no := false
	ai := &scriptedAI{match: &no, conf: 0.91}
	srv := newTestServer(t, ai, &recordingMirror{})
	res := postClip(t, srv, clipMeta("phone", "22222222-2222-2222-2222-222222222222"), wavBytes())
	if res.Code != http.StatusOK {
		t.Fatal(res.Body.String())
	}
	got := reviews(t, srv, "phone")
	if len(got) != 1 || got[0].Status != "drop" {
		t.Fatalf("reject %+v", got)
	}

	unsure := newTestServer(t, &scriptedAI{match: &no, conf: 0.2, err: os.ErrClosed}, &recordingMirror{})
	old := clipMeta("phone", "33333333-3333-3333-3333-333333333333")
	old["captured_at"] = time.Now().Add(-11 * time.Minute).UTC().Format(time.RFC3339)
	res = postClip(t, unsure, old, wavBytes())
	if res.Code != http.StatusOK {
		t.Fatal(res.Body.String())
	}
	pending := reviews(t, unsure, "phone")
	if len(pending) != 1 || pending[0].Status != "pending" {
		t.Fatalf("before promote %+v", pending)
	}
	unsure.Promote(time.Now())
	alarmed := reviews(t, unsure, "phone")
	if len(alarmed) != 1 || alarmed[0].Status != "alarm" {
		t.Fatalf("deadline %+v", alarmed)
	}
}

func TestAuthAndPlainWavIsCompressed(t *testing.T) {
	dir := t.TempDir()
	ai := &scriptedAI{err: os.ErrClosed}
	mirror := &recordingMirror{}
	srv, err := New(Config{DataDir: dir, Token: "secret", Deadline: DefaultDeadline, Sync: true}, ai, mirror)
	if err != nil {
		t.Fatal(err)
	}
	res := postClip(t, srv, clipMeta("phone", "44444444-4444-4444-4444-444444444444"), wavBytes())
	if res.Code != http.StatusUnauthorized {
		t.Fatalf("status %d", res.Code)
	}
	req := multipartRequest(t, clipMeta("phone", "44444444-4444-4444-4444-444444444444"), wavBytes())
	req.Header.Set("Authorization", "Bearer secret")
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("authed %d %s", rec.Code, rec.Body.String())
	}
	if len(mirror.body) < 2 || mirror.body[0] != 0x78 {
		t.Fatalf("wav was not compressed for fileserver")
	}
}

type recordingMirror struct {
	body []byte
}

func (m *recordingMirror) Upload(_ context.Context, _ string, body []byte) (string, error) {
	m.body = append([]byte(nil), body...)
	return "remote-1", nil
}

func newTestServer(t *testing.T, ai Analyzer, mirror Mirror) *Server {
	t.Helper()
	srv, err := New(Config{DataDir: t.TempDir(), Deadline: DefaultDeadline, Sync: true}, ai, mirror)
	if err != nil {
		t.Fatal(err)
	}
	return srv
}

func clipMeta(device, client string) map[string]any {
	return map[string]any{
		"client_id":   client,
		"device_id":   device,
		"target_name": "BEEP",
		"captured_at": time.Now().UTC().Format(time.RFC3339),
		"similarity":  0.61,
		"energy":      0.02,
		"speech":      false,
		"duration":    0.4,
		"pitch_hz":    880,
		"pitched":     true,
		"partials":    []float64{0.5, 0.2},
		"codec":       "zlib",
	}
}

func postClip(t *testing.T, srv *Server, meta map[string]any, body []byte) *httptest.ResponseRecorder {
	t.Helper()
	req := multipartRequest(t, meta, body)
	rec := httptest.NewRecorder()
	srv.ServeHTTP(rec, req)
	return rec
}

func multipartRequest(t *testing.T, meta map[string]any, body []byte) *http.Request {
	t.Helper()
	var buf bytes.Buffer
	writer := multipart.NewWriter(&buf)
	raw, err := json.Marshal(meta)
	if err != nil {
		t.Fatal(err)
	}
	if err := writer.WriteField("meta", string(raw)); err != nil {
		t.Fatal(err)
	}
	part, err := writer.CreateFormFile("file", "clip.zz")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := part.Write(body); err != nil {
		t.Fatal(err)
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPost, "/v1/clips", &buf)
	req.Header.Set("Content-Type", writer.FormDataContentType())
	return req
}

func reviews(t *testing.T, srv *Server, device string) []Clip {
	t.Helper()
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/v1/reviews?device_id="+device, nil)
	srv.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("reviews %d %s", rec.Code, rec.Body.String())
	}
	var payload struct {
		Reviews []Clip `json:"reviews"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &payload); err != nil {
		t.Fatal(err)
	}
	return payload.Reviews
}

func wavBytes() []byte {
	body := bytes.Repeat([]byte{0}, 256)
	copy(body, []byte("RIFF"))
	return body
}

func zlibBytes(t *testing.T, plain []byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	writer := zlib.NewWriter(&buf)
	if _, err := writer.Write(plain); err != nil {
		t.Fatal(err)
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestClients(t *testing.T) {
	var gotToken string
	var gotName string
	fs := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotToken = r.Header.Get("X-Internal-Token")
		if _, header, err := r.FormFile("file"); err == nil {
			gotName = header.Filename
		}
		_ = json.NewEncoder(w).Encode(map[string]string{"id": "abc123"})
	}))
	defer fs.Close()
	id, err := (FileServer{BaseURL: fs.URL, Token: "fs-token"}).Upload(context.Background(), "clip.zz", []byte{1, 2, 3})
	if err != nil || id != "abc123" || gotToken != "fs-token" || gotName != "clip.zz" {
		t.Fatalf("fileserver id=%s token=%s name=%s err=%v", id, gotToken, gotName, err)
	}

	yes := true
	ai := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/rpc/sound-match/review" {
			t.Errorf("path %s", r.URL.Path)
		}
		_, _ = io.Copy(io.Discard, r.Body)
		_ = json.NewEncoder(w).Encode(map[string]any{"match": yes, "confidence": 0.7, "reason": "close"})
	}))
	defer ai.Close()
	match, conf, reason, err := (AIGateway{BaseURL: ai.URL, Token: "ai"}).Review(context.Background(), Clip{TargetName: "BEEP"})
	if err != nil || match == nil || !*match || conf != 0.7 || reason != "close" {
		t.Fatalf("ai match=%v conf=%v reason=%s err=%v", match, conf, reason, err)
	}
}
