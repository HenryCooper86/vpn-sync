package ratelimit

import (
	"math"
	"sync"
	"testing"
	"testing/synctest"
	"time"
)

// waits is how long each of these takes, one after the other, on a clock that only goes on while everybody sleeps.
func waits(b *Bucket, counts ...int64) (all []time.Duration) {
	for _, n := range counts {
		from := time.Now()
		b.Wait(n)
		all = append(all, time.Since(from))
	}
	return all
}

func near(a, b time.Duration) bool { return (a - b).Abs() < time.Microsecond }

func TestRateAndBurst(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		b := NewBucketWithRate(1000, 500)
		// what it holds is there at once, and after that a token a millisecond
		want := []time.Duration{0, 0, 100 * time.Millisecond, 250 * time.Millisecond, 2 * time.Second}
		for i, d := range waits(b, 200, 300, 100, 250, 2000) {
			if !near(d, want[i]) {
				t.Errorf("%d: waited %v, not %v", i, d, want[i])
			}
		}
		// it fills up again while nobody asks, to what it holds and no further
		time.Sleep(200 * time.Millisecond)
		if d := waits(b, 200, 10); !near(d[0], 0) || !near(d[1], 10*time.Millisecond) {
			t.Errorf("after a while: %v", d)
		}
		time.Sleep(time.Hour)
		if d := waits(b, 500, 1); !near(d[0], 0) || !near(d[1], time.Millisecond) {
			t.Errorf("after an hour: %v", d)
		}
	})
}

func TestManyAtOnce(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		b := NewBucketWithRate(100, 10)
		from := time.Now()
		var all sync.WaitGroup
		for range 20 {
			all.Go(func() {
				for range 10 {
					b.Wait(1)
				}
			})
		}
		all.Wait()
		// 200 tokens, 10 of which were there
		if d := time.Since(from); !near(d, 1900*time.Millisecond) {
			t.Errorf("took %v", d)
		}
	})
}

func TestNothingToWaitFor(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		for name, b := range map[string]*Bucket{
			"no rate": NewBucketWithRate(0, 5), "a rate below 0": NewBucketWithRate(-1, 5), "a rate that is no number": NewBucketWithRate(math.NaN(), 5),
			"holds nothing": NewBucketWithRate(5, 0), "holds less than nothing": NewBucketWithRate(5, -5), "no end of a rate": NewBucketWithRate(math.Inf(1), 5),
		} {
			for _, d := range waits(b, 1, 1000, 0, -1) {
				if d != 0 {
					t.Errorf("%s: waited %v", name, d)
				}
			}
		}
		b := NewBucketWithRate(1, 1)
		if d := waits(b, 0, -100, math.MinInt64, 1, 1); d[0] != 0 || d[1] != 0 || d[2] != 0 || d[3] != 0 || !near(d[4], time.Second) {
			t.Errorf("0 and less, then 1 and 1: %v", d)
		}
		if d := NewBucketWithRate(1e-9, 1).take(math.MaxInt64); d <= 0 {
			t.Errorf("far too many: %v", d)
		}
	})
}

// And with a real clock, roughly.
func TestWaitBlocks(t *testing.T) {
	b := NewBucketWithRate(1000, 1)
	from := time.Now()
	b.Wait(101)
	if d := time.Since(from); d < 95*time.Millisecond || d > 5*time.Second {
		t.Errorf("waited %v", d)
	}
}
