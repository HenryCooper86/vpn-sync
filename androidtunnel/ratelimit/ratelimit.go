// Package ratelimit is VPN Sync's own, and under its licence (MIT). It has the name of another one because it stands in
// for that one: Xray's Reality code asks for github.com/juju/ratelimit, whose licence doesn't go with this library's, and
// go.mod puts this in its place. It was written from what Reality calls and from what a token bucket is, without the
// other's code, and has nothing in it that isn't called: a bucket, and waiting for it.
//
// Reality's server slows down with it those who aren't its clients. The apps are only ever a client, so nothing here runs
// in them; it still does what it says.
package ratelimit

import (
	"sync"
	"time"
)

// Bucket holds up to so many tokens, and is filled again at a steady rate. It's full at first. Any goroutine may use it.
type Bucket struct {
	rate, capacity float64 // tokens a second, and at most

	mu     sync.Mutex
	tokens float64 // below 0: that many are promised to those who wait
	at     time.Time
}

// NewBucketWithRate is a bucket that gets rate tokens a second and holds capacity of them. With a rate or a capacity that
// isn't above 0 there would never be a token to wait for: such a bucket doesn't hold anybody up.
func NewBucketWithRate(rate float64, capacity int64) *Bucket {
	if !(rate > 0) || capacity <= 0 { // (not above 0 is also what isn't a number)
		return &Bucket{}
	}
	return &Bucket{rate: rate, capacity: float64(capacity), tokens: float64(capacity), at: time.Now()}
}

// Wait takes count tokens, and returns once the bucket has had them: at once if they are there. It may be more than the
// bucket holds, which only takes longer. Who comes later waits longer. 0 or less takes nothing.
func (b *Bucket) Wait(count int64) {
	if d := b.take(count); d > 0 {
		time.Sleep(d)
	}
}

func (b *Bucket) take(count int64) time.Duration {
	if count <= 0 || b.rate == 0 {
		return 0
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	now := time.Now()
	b.tokens = min(b.capacity, b.tokens+now.Sub(b.at).Seconds()*b.rate) - float64(count)
	b.at = now
	if b.tokens >= 0 {
		return 0
	}
	const longest = 1 << 62 // (about 146 years: more than that isn't a Duration)
	return time.Duration(min(-b.tokens/b.rate*float64(time.Second), longest))
}
