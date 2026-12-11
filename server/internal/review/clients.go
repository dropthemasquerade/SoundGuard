package review

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"strings"
	"time"
)

type Analyzer interface {
	Review(ctx context.Context, clip Clip) (match *bool, confidence float64, reason string, err error)
}

type Mirror interface {
	Upload(ctx context.Context, filename string, body []byte) (remoteID string, err error)
}

type AIGateway struct {
	BaseURL string
	Token   string
	Client  *http.Client
}

func (g AIGateway) Review(ctx context.Context, clip Clip) (*bool, float64, string, error) {
	if strings.TrimSpace(g.BaseURL) == "" {
		return nil, 0, "", fmt.Errorf("ai gateway not configured")
	}
	payload := map[string]any{
		"target_name":   clip.TargetName,
		"duration":      clip.Duration,
		"pitch_hz":      clip.PitchHz,
		"pitched":       clip.Pitched,
		"partials":      clip.Partials,
		"harmonicity":   clip.Harmonicity,
		"similarity":    clip.Similarity,
		"energy":        clip.Energy,
		"speech":        clip.Speech,
		"partial_match": clip.PartialMatch,
		"sound_kind":    clip.SoundKind,
		"clip_id":       clip.ID,
		"remote_id":     clip.RemoteID,
	}
	raw, err := json.Marshal(payload)
	if err != nil {
		return nil, 0, "", err
	}
	url := strings.TrimRight(g.BaseURL, "/") + "/rpc/sound-match/review"
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(raw))
	if err != nil {
		return nil, 0, "", err
	}
	req.Header.Set("Content-Type", "application/json")
	if token := strings.TrimSpace(g.Token); token != "" {
		req.Header.Set("X-Internal-Token", token)
	}
	client := g.Client
	if client == nil {
		client = &http.Client{Timeout: 50 * time.Second}
	}
	resp, err := client.Do(req)
	if err != nil {
		return nil, 0, "", err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return nil, 0, "", err
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, 0, "", fmt.Errorf("ai gateway status %d", resp.StatusCode)
	}
	var parsed struct {
		Match      *bool   `json:"match"`
		Confidence float64 `json:"confidence"`
		Reason     string  `json:"reason"`
		Error      string  `json:"error"`
	}
	if err := json.Unmarshal(body, &parsed); err != nil {
		return nil, 0, "", err
	}
	if parsed.Error != "" {
		return nil, 0, parsed.Reason, fmt.Errorf("%s", parsed.Error)
	}
	if parsed.Match == nil {
		return nil, 0, parsed.Reason, fmt.Errorf("ai gateway omitted match")
	}
	return parsed.Match, parsed.Confidence, parsed.Reason, nil
}

type FileServer struct {
	BaseURL string
	Token   string
	Client  *http.Client
}

func (f FileServer) Upload(ctx context.Context, filename string, body []byte) (string, error) {
	if strings.TrimSpace(f.BaseURL) == "" {
		return "", nil
	}
	var buf bytes.Buffer
	writer := multipart.NewWriter(&buf)
	part, err := writer.CreateFormFile("file", filename)
	if err != nil {
		return "", err
	}
	if _, err := part.Write(body); err != nil {
		return "", err
	}
	if err := writer.Close(); err != nil {
		return "", err
	}
	url := strings.TrimRight(f.BaseURL, "/") + "/rpc/fs/blob"
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, &buf)
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", writer.FormDataContentType())
	if token := strings.TrimSpace(f.Token); token != "" {
		req.Header.Set("X-Internal-Token", token)
	}
	client := f.Client
	if client == nil {
		client = &http.Client{Timeout: 20 * time.Second}
	}
	resp, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return "", err
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return "", fmt.Errorf("fileserver status %d", resp.StatusCode)
	}
	var parsed struct {
		ID    string `json:"id"`
		Error string `json:"error"`
	}
	if err := json.Unmarshal(raw, &parsed); err != nil {
		return "", err
	}
	if parsed.Error != "" || parsed.ID == "" {
		if parsed.Error == "" {
			parsed.Error = "fileserver omitted id"
		}
		return "", fmt.Errorf("%s", parsed.Error)
	}
	return parsed.ID, nil
}
