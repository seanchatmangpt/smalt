package dev

import (
	"context"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

func TestTerminateWithDeadlineEscalatesToSIGKILL(t *testing.T) {
	ready := filepath.Join(t.TempDir(), "ready")
	script := "trap '' TERM; : > " + ready + "; while true; do sleep 1; done"
	cmd := exec.Command("/bin/sh", "-c", script)
	if err := cmd.Start(); err != nil {
		t.Fatalf("start: %v", err)
	}
	pid := cmd.Process.Pid

	// Bounded poll until the TERM trap is installed.
	deadline := time.Now().Add(10 * time.Second)
	for {
		if _, err := os.Stat(ready); err == nil {
			break
		}
		if !time.Now().Before(deadline) {
			_ = cmd.Process.Kill()
			_ = cmd.Wait()
			t.Fatalf("worker never became ready")
		}
		// SLEEP-CLASS: POLL-STEP
		time.Sleep(5 * time.Millisecond)
	}

	done := make(chan struct{})
	go func() {
		terminateWithDeadline(cmd, 200*time.Millisecond)
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		t.Fatalf("terminateWithDeadline did not return for SIGTERM-ignoring worker")
	}
	if err := syscall.Kill(pid, 0); err != syscall.ESRCH {
		t.Fatalf("expected pid %d gone (ESRCH), got %v", pid, err)
	}
}

func TestSupervisorLifecycle(t *testing.T) {
	tmpDir := t.TempDir()
	sockPath := filepath.Join(tmpDir, "lifecycle.sock")
	binPath := filepath.Join(tmpDir, "dummy_bin")

	// Create dummy executable script
	dummyScript := "#!/bin/sh\nsleep 10\n"
	if err := os.WriteFile(binPath, []byte(dummyScript), 0o755); err != nil {
		t.Fatalf("failed to create dummy script: %v", err)
	}

	opts := SupervisorOptions{
		SocketPath: sockPath,
		BinaryPath: binPath,
	}

	sup, err := NewSupervisor(opts)
	if err != nil {
		t.Fatalf("NewSupervisor: %v", err)
	}
	defer sup.Close()

	// Verify pre-bound UDS socket accepts connection
	c, err := net.Dial("unix", sockPath)
	if err != nil {
		t.Fatalf("failed to dial supervisor socket: %v", err)
	}
	c.Close()

	// Test SpawnWorker launches process
	cmd, err := sup.SpawnWorker()
	if err != nil {
		t.Fatalf("SpawnWorker failed: %v", err)
	}
	if cmd.Process == nil || cmd.Process.Pid <= 0 {
		t.Fatalf("expected valid running worker process, got: %+v", cmd.Process)
	}

	firstPid := cmd.Process.Pid

	// Test second worker spawn drains first worker
	cmd2, err := sup.SpawnWorker()
	if err != nil {
		t.Fatalf("second SpawnWorker failed: %v", err)
	}
	secondPid := cmd2.Process.Pid
	if secondPid == firstPid {
		t.Fatalf("expected different pid for new worker, got %d", secondPid)
	}

	// Bounded poll: drain goroutine must terminate and reap the first worker.
	deadline := time.Now().Add(10 * time.Second)
	for syscall.Kill(firstPid, 0) != syscall.ESRCH {
		if !time.Now().Before(deadline) {
			t.Fatalf("first worker pid %d not drained within deadline", firstPid)
		}
		// SLEEP-CLASS: POLL-STEP
		time.Sleep(5 * time.Millisecond)
	}

	// Close supervisor and verify clean cleanup
	if err := sup.Close(); err != nil {
		t.Fatalf("Close failed: %v", err)
	}

	// Verify socket was removed on close
	if _, err := os.Stat(sockPath); !os.IsNotExist(err) {
		t.Fatalf("expected socket %s to be removed on close, err: %v", sockPath, err)
	}
}

func TestSupervisorBuildFailureDiagnostic(t *testing.T) {
	tmpDir := t.TempDir()
	sockPath := filepath.Join(tmpDir, "diag.sock")
	targetBin := filepath.Join(tmpDir, "unbuildable_bin")

	var reportedDiag string
	var reportedErr error

	opts := SupervisorOptions{
		SocketPath: sockPath,
		CmdPath:    filepath.Join(tmpDir, "non_existent_cmd"),
		OnCompile: func(err error, diagStr string) {
			reportedErr = err
			reportedDiag = diagStr
		},
	}

	sup, err := NewSupervisor(opts)
	if err != nil {
		t.Fatalf("NewSupervisor: %v", err)
	}
	defer sup.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()

	err = sup.Build(ctx, targetBin)
	if err == nil {
		t.Fatalf("expected build error for non-existent cmd, got nil")
	}

	if reportedErr == nil {
		t.Fatalf("expected OnCompile callback to record build error")
	}
	if reportedDiag == "" {
		t.Fatalf("expected non-empty diagnostic message in OnCompile callback")
	}
}

func TestWaitDialableLiveAndDead(t *testing.T) {
	sockPath := filepath.Join(t.TempDir(), "poll.sock")

	// Dead address: bounded poll returns false after the deadline.
	if waitDialable("unix", sockPath, 50*time.Millisecond) {
		t.Fatalf("expected false for address with no listener")
	}

	ln, err := net.Listen("unix", sockPath)
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	defer ln.Close()

	if !waitDialable("unix", sockPath, 2*time.Second) {
		t.Fatalf("expected true for live listener")
	}
}
