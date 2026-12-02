package main

import (
	"net/http"
	"testing"
	"time"
)

func TestPprofServerWriteTimeoutCoversCPUProfile(t *testing.T) {
	t.Parallel()
	s := pprofServer("127.0.0.1:0", http.NewServeMux())
	if s.WriteTimeout < 35*time.Second {
		t.Fatalf("WriteTimeout = %v, want >= 35s", s.WriteTimeout)
	}
	if s.ReadHeaderTimeout != 3*time.Second {
		t.Fatalf("ReadHeaderTimeout = %v, want 3s", s.ReadHeaderTimeout)
	}
}

func TestBoundedServerKeepsShortWriteTimeout(t *testing.T) {
	t.Parallel()
	s := boundedServer("127.0.0.1:0", http.NewServeMux())
	if s.WriteTimeout != 5*time.Second {
		t.Fatalf("boundedServer WriteTimeout = %v, want 5s", s.WriteTimeout)
	}
}
