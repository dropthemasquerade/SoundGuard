package review

import "time"

// ConfidentReject matches CloudReviewPolicy.confidentReject in the app.
const ConfidentReject = 0.75

// DefaultDeadline matches CloudReviewPolicy.deadline.
const DefaultDeadline = 10 * time.Minute

// Decide is recall-first. A confident rejection is the only quiet outcome.
// Anything still open at the deadline becomes an alarm.
func Decide(match *bool, confidence float64, age, deadline time.Duration) string {
	if deadline <= 0 {
		deadline = DefaultDeadline
	}
	if match != nil && *match {
		return "alarm"
	}
	if match != nil && !*match && confidence >= ConfidentReject {
		return "drop"
	}
	if age >= deadline {
		return "alarm"
	}
	return "pending"
}
