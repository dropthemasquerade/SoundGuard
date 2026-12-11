package review

import (
	"os"
	"time"
)

type Config struct {
	Addr            string
	DataDir         string
	Token           string
	FileServerURL   string
	FileServerToken string
	AIURL           string
	AIToken         string
	Deadline        time.Duration
	Sync            bool
}

func FromEnv() Config {
	cfg := Config{
		Addr:            env("ADDR", ":8780"),
		DataDir:         env("DATA_DIR", "data"),
		Token:           os.Getenv("REVIEW_TOKEN"),
		FileServerURL:   os.Getenv("FILESERVER_URL"),
		FileServerToken: os.Getenv("FILESERVER_TOKEN"),
		AIURL:           os.Getenv("AI_GATEWAY_URL"),
		AIToken:         os.Getenv("AI_GATEWAY_TOKEN"),
		Deadline:        DefaultDeadline,
	}
	if raw := os.Getenv("REVIEW_DEADLINE"); raw != "" {
		if parsed, err := time.ParseDuration(raw); err == nil && parsed > 0 {
			cfg.Deadline = parsed
		}
	}
	return cfg
}

func env(key, fallback string) string {
	if value := os.Getenv(key); value != "" {
		return value
	}
	return fallback
}
