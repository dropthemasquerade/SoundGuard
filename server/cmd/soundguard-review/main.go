package main

import (
	"log"
	"net/http"

	"github.com/dropthemasquerade/SoundGuard/server/internal/review"
)

func main() {
	cfg := review.FromEnv()
	srv, err := review.New(cfg, nil, nil)
	if err != nil {
		log.Fatal(err)
	}
	log.Printf("soundguard review listening on %s", cfg.Addr)
	if cfg.Token == "" {
		log.Print("REVIEW_TOKEN is empty; /v1 accepts every caller")
	}
	log.Fatal(http.ListenAndServe(cfg.Addr, srv))
}
