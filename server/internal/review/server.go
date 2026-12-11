package review

import (
	"bytes"
	"compress/gzip"
	"compress/zlib"
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

type Clip struct {
	ID           string    `json:"id"`
	ClientID     string    `json:"client_id"`
	DeviceID     string    `json:"device_id"`
	TargetName   string    `json:"target_name"`
	CapturedAt   time.Time `json:"captured_at"`
	Deadline     time.Time `json:"deadline"`
	Similarity   float64   `json:"similarity"`
	Energy       float64   `json:"energy"`
	Speech       bool      `json:"speech"`
	PartialMatch float64   `json:"partial_match"`
	Duration     float64   `json:"duration"`
	PitchHz      float64   `json:"pitch_hz"`
	Pitched      bool      `json:"pitched"`
	Partials     []float64 `json:"partials,omitempty"`
	Harmonicity  float64   `json:"harmonicity"`
	SoundKind    string    `json:"sound_kind,omitempty"`
	Codec        string    `json:"codec"`
	RemoteID     string    `json:"remote_id,omitempty"`
	Status       string    `json:"status"`
	Match        *bool     `json:"match,omitempty"`
	Confidence   float64   `json:"confidence"`
	Reason       string    `json:"reason,omitempty"`
	UpdatedAt    time.Time `json:"updated_at"`
}

type metaRequest struct {
	ClientID     string    `json:"client_id"`
	DeviceID     string    `json:"device_id"`
	TargetName   string    `json:"target_name"`
	CapturedAt   time.Time `json:"captured_at"`
	Similarity   float64   `json:"similarity"`
	Energy       float64   `json:"energy"`
	Speech       bool      `json:"speech"`
	PartialMatch float64   `json:"partial_match"`
	Duration     float64   `json:"duration"`
	PitchHz      float64   `json:"pitch_hz"`
	Pitched      bool      `json:"pitched"`
	Partials     []float64 `json:"partials"`
	Harmonicity  float64   `json:"harmonicity"`
	SoundKind    string    `json:"sound_kind"`
	Codec        string    `json:"codec"`
	PCMBytes     int       `json:"pcm_bytes"`
}

type Server struct {
	cfg      Config
	analyzer Analyzer
	mirror   Mirror
	mu       sync.Mutex
	clips    []Clip
	index    string
}

func New(cfg Config, analyzer Analyzer, mirror Mirror) (*Server, error) {
	if cfg.DataDir == "" {
		cfg.DataDir = "data"
	}
	if cfg.Deadline <= 0 {
		cfg.Deadline = DefaultDeadline
	}
	if err := os.MkdirAll(filepath.Join(cfg.DataDir, "clips"), 0o755); err != nil {
		return nil, err
	}
	if analyzer == nil {
		analyzer = AIGateway{BaseURL: cfg.AIURL, Token: cfg.AIToken}
	}
	if mirror == nil {
		mirror = FileServer{BaseURL: cfg.FileServerURL, Token: cfg.FileServerToken}
	}
	srv := &Server{
		cfg:      cfg,
		analyzer: analyzer,
		mirror:   mirror,
		index:    filepath.Join(cfg.DataDir, "reviews.json"),
	}
	if err := srv.load(); err != nil {
		return nil, err
	}
	if !cfg.Sync {
		go srv.sweep()
	}
	return srv, nil
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path == "/healthz" && r.Method == http.MethodGet {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok"))
		return
	}
	if !s.authorized(r) {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	switch {
	case r.Method == http.MethodPost && r.URL.Path == "/v1/clips":
		s.upload(w, r)
	case r.Method == http.MethodGet && strings.HasPrefix(r.URL.Path, "/v1/clips/"):
		s.download(w, r)
	case r.Method == http.MethodGet && r.URL.Path == "/v1/reviews":
		s.list(w, r)
	default:
		http.NotFound(w, r)
	}
}

func (s *Server) authorized(r *http.Request) bool {
	token := s.cfg.Token
	if token == "" {
		return true
	}
	got := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
	if len(got) != len(token) {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(got), []byte(token)) == 1
}

func (s *Server) upload(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, 2<<20)
	if err := r.ParseMultipartForm(2 << 20); err != nil {
		http.Error(w, "bad upload", http.StatusBadRequest)
		return
	}
	metaRaw := r.FormValue("meta")
	var meta metaRequest
	if err := json.Unmarshal([]byte(metaRaw), &meta); err != nil {
		http.Error(w, "bad meta", http.StatusBadRequest)
		return
	}
	file, _, err := r.FormFile("file")
	if err != nil {
		http.Error(w, "missing file", http.StatusBadRequest)
		return
	}
	defer file.Close()
	body, err := io.ReadAll(io.LimitReader(file, 2<<20+1))
	if err != nil {
		http.Error(w, "bad file", http.StatusBadRequest)
		return
	}
	clip, stored, err := s.accept(meta, body)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	writeJSON(w, http.StatusOK, clip)
	if stored != nil {
		s.enqueue(clip.ID, stored)
	}
}

func (s *Server) accept(meta metaRequest, body []byte) (Clip, []byte, error) {
	meta.DeviceID = strings.TrimSpace(meta.DeviceID)
	meta.ClientID = strings.TrimSpace(meta.ClientID)
	meta.TargetName = oneLine(meta.TargetName, 80)
	if meta.TargetName == "" {
		meta.TargetName = "TARGET"
	}
	if meta.DeviceID == "" || len(meta.DeviceID) > 80 || meta.ClientID == "" {
		return Clip{}, nil, errors.New("device_id and client_id are required")
	}
	if meta.PCMBytes < 0 || meta.PCMBytes > 2_000_000 {
		return Clip{}, nil, errors.New("pcm_bytes out of range")
	}
	if err := validateAudio(body); err != nil {
		return Clip{}, nil, err
	}
	stored := compressForStore(body)
	now := time.Now()
	if meta.CapturedAt.IsZero() {
		meta.CapturedAt = now
	}
	if len(meta.Partials) > 8 {
		meta.Partials = meta.Partials[:8]
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	if existing := s.findClient(meta.DeviceID, meta.ClientID); existing != nil {
		return *existing, nil, nil
	}
	clip := Clip{
		ID:           newID(),
		ClientID:     meta.ClientID,
		DeviceID:     meta.DeviceID,
		TargetName:   meta.TargetName,
		CapturedAt:   meta.CapturedAt.UTC(),
		Deadline:     meta.CapturedAt.Add(s.cfg.Deadline).UTC(),
		Similarity:   clamp01(meta.Similarity),
		Energy:       meta.Energy,
		Speech:       meta.Speech,
		PartialMatch: clamp01(meta.PartialMatch),
		Duration:     meta.Duration,
		PitchHz:      meta.PitchHz,
		Pitched:      meta.Pitched,
		Partials:     meta.Partials,
		Harmonicity:  meta.Harmonicity,
		SoundKind:    knownKind(meta.SoundKind),
		Codec:        storedCodec(stored),
		Status:       "pending",
		UpdatedAt:    now.UTC(),
	}
	if err := os.WriteFile(s.clipPath(clip.ID), stored, 0o644); err != nil {
		return Clip{}, nil, err
	}
	s.clips = append(s.clips, clip)
	if err := s.saveLocked(); err != nil {
		return Clip{}, nil, err
	}
	return clip, stored, nil
}

func (s *Server) enqueue(id string, body []byte) {
	if s.cfg.Sync {
		s.mirrorClip(id, body)
		s.analyzeClip(id)
		return
	}
	copied := append([]byte(nil), body...)
	go s.mirrorClip(id, copied)
	go s.analyzeClip(id)
}

func (s *Server) mirrorClip(id string, body []byte) {
	remote, err := s.mirror.Upload(context.Background(), "clip.zz", body)
	if err != nil {
		log.Printf("fileserver mirror %s: %v", id, err)
		return
	}
	if remote == "" {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if clip := s.findID(id); clip != nil {
		clip.RemoteID = remote
		clip.UpdatedAt = time.Now().UTC()
		_ = s.saveLocked()
	}
}

func (s *Server) analyzeClip(id string) {
	s.mu.Lock()
	clip := s.findID(id)
	if clip == nil || clip.Status != "pending" {
		s.mu.Unlock()
		return
	}
	current := *clip
	s.mu.Unlock()

	match, confidence, reason, err := s.analyzer.Review(context.Background(), current)
	s.mu.Lock()
	defer s.mu.Unlock()
	clip = s.findID(id)
	if clip == nil || clip.Status != "pending" {
		return
	}
	if err != nil {
		clip.Reason = oneLine(err.Error(), 200)
		clip.UpdatedAt = time.Now().UTC()
		_ = s.saveLocked()
		return
	}
	age := time.Since(clip.CapturedAt)
	clip.Status = Decide(match, confidence, age, s.cfg.Deadline)
	clip.Match = match
	clip.Confidence = confidence
	clip.Reason = oneLine(reason, 200)
	clip.UpdatedAt = time.Now().UTC()
	_ = s.saveLocked()
}

func (s *Server) Promote(now time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	changed := false
	for i := range s.clips {
		if s.clips[i].Status != "pending" {
			continue
		}
		if now.Sub(s.clips[i].CapturedAt) < s.cfg.Deadline {
			continue
		}
		s.clips[i].Status = "alarm"
		if s.clips[i].Reason == "" {
			s.clips[i].Reason = "no confident rejection before deadline"
		}
		s.clips[i].UpdatedAt = now.UTC()
		changed = true
	}
	if changed {
		_ = s.saveLocked()
	}
}

func (s *Server) sweep() {
	ticker := time.NewTicker(15 * time.Second)
	defer ticker.Stop()
	for now := range ticker.C {
		s.Promote(now)
	}
}

func (s *Server) list(w http.ResponseWriter, r *http.Request) {
	device := strings.TrimSpace(r.URL.Query().Get("device_id"))
	if device == "" {
		http.Error(w, "device_id is required", http.StatusBadRequest)
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]Clip, 0)
	cutoff := time.Now().Add(-24 * time.Hour)
	for _, clip := range s.clips {
		if clip.DeviceID == device && clip.UpdatedAt.After(cutoff) {
			out = append(out, clip)
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"reviews": out})
}

func (s *Server) download(w http.ResponseWriter, r *http.Request) {
	id := strings.TrimPrefix(r.URL.Path, "/v1/clips/")
	if id == "" || strings.Contains(id, "/") || strings.Contains(id, "..") {
		http.NotFound(w, r)
		return
	}
	path := s.clipPath(id)
	if _, err := os.Stat(path); err != nil {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", "application/octet-stream")
	http.ServeFile(w, r, path)
}

func (s *Server) clipPath(id string) string {
	return filepath.Join(s.cfg.DataDir, "clips", id+".bin")
}

func (s *Server) findClient(device, client string) *Clip {
	for i := range s.clips {
		if s.clips[i].DeviceID == device && s.clips[i].ClientID == client {
			return &s.clips[i]
		}
	}
	return nil
}

func (s *Server) findID(id string) *Clip {
	for i := range s.clips {
		if s.clips[i].ID == id {
			return &s.clips[i]
		}
	}
	return nil
}

func (s *Server) load() error {
	raw, err := os.ReadFile(s.index)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if len(bytes.TrimSpace(raw)) == 0 {
		return nil
	}
	return json.Unmarshal(raw, &s.clips)
}

func (s *Server) saveLocked() error {
	raw, err := json.MarshalIndent(s.clips, "", "  ")
	if err != nil {
		return err
	}
	tmp := s.index + ".tmp"
	if err := os.WriteFile(tmp, raw, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, s.index)
}

func validateAudio(body []byte) error {
	if len(body) < 12 || len(body) > 2<<20 {
		return errors.New("clip size out of range")
	}
	plain, err := inflateAudio(body)
	if err != nil {
		return err
	}
	if len(plain) < 12 || !bytes.HasPrefix(plain, []byte("RIFF")) {
		return errors.New("clip is not wav")
	}
	return nil
}

func inflateAudio(body []byte) ([]byte, error) {
	if bytes.HasPrefix(body, []byte("RIFF")) {
		return body, nil
	}
	if len(body) >= 2 && body[0] == 0x1f && body[1] == 0x8b {
		reader, err := gzip.NewReader(bytes.NewReader(body))
		if err != nil {
			return nil, err
		}
		defer reader.Close()
		return io.ReadAll(io.LimitReader(reader, 2<<20+1))
	}
	if len(body) >= 2 && body[0] == 0x78 {
		reader, err := zlib.NewReader(bytes.NewReader(body))
		if err != nil {
			return nil, err
		}
		defer reader.Close()
		return io.ReadAll(io.LimitReader(reader, 2<<20+1))
	}
	return nil, errors.New("unsupported clip encoding")
}

func compressForStore(body []byte) []byte {
	if len(body) >= 2 && (body[0] == 0x78 || (body[0] == 0x1f && body[1] == 0x8b)) {
		return append([]byte(nil), body...)
	}
	var buf bytes.Buffer
	writer := zlib.NewWriter(&buf)
	_, _ = writer.Write(body)
	_ = writer.Close()
	if buf.Len() == 0 || buf.Len() >= len(body) {
		return append([]byte(nil), body...)
	}
	return buf.Bytes()
}

func writeJSON(w http.ResponseWriter, code int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(value)
}

func clamp01(value float64) float64 {
	if value < 0 {
		return 0
	}
	if value > 1 {
		return 1
	}
	return value
}

func knownKind(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "voice", "electronic", "animal", "mechanical", "instrument":
		return strings.ToLower(strings.TrimSpace(raw))
	default:
		return ""
	}
}

func oneLine(text string, max int) string {
	text = strings.TrimSpace(strings.ReplaceAll(text, "\n", " "))
	runes := []rune(text)
	if max > 0 && len(runes) > max {
		return string(runes[:max])
	}
	return text
}

func storedCodec(body []byte) string {
	if len(body) >= 2 && body[0] == 0x1f && body[1] == 0x8b {
		return "gzip"
	}
	if len(body) >= 2 && body[0] == 0x78 {
		return "zlib"
	}
	return "wav"
}

func newID() string {
	var raw [16]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return fmt.Sprintf("%d", time.Now().UnixNano())
	}
	raw[6] = (raw[6] & 0x0f) | 0x40
	raw[8] = (raw[8] & 0x3f) | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", raw[0:4], raw[4:6], raw[6:8], raw[8:10], raw[10:])
}
