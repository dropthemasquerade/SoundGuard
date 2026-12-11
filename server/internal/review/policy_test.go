package review

import (
	"testing"
	"time"
)

func TestDecideRecall(t *testing.T) {
	yes := true
	no := false
	deadline := 10 * time.Minute
	if got := Decide(&yes, 0.4, time.Minute, deadline); got != "alarm" {
		t.Fatalf("match: %s", got)
	}
	if got := Decide(&no, 0.9, time.Minute, deadline); got != "drop" {
		t.Fatalf("reject: %s", got)
	}
	if got := Decide(&no, 0.2, 9*time.Minute, deadline); got != "pending" {
		t.Fatalf("unsure early: %s", got)
	}
	if got := Decide(&no, 0.2, 10*time.Minute, deadline); got != "alarm" {
		t.Fatalf("unsure deadline: %s", got)
	}
	if got := Decide(nil, 0, 10*time.Minute, deadline); got != "alarm" {
		t.Fatalf("no answer: %s", got)
	}
}
