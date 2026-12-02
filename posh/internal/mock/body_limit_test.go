package mock_test

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"

	"smalt.dev/posh/internal/mock"
)

type envelope struct {
	Error struct {
		Code string `json:"code"`
	} `json:"error"`
}

func decodeEnvelope(t *testing.T, body io.Reader) envelope {
	t.Helper()
	var e envelope
	if err := json.NewDecoder(body).Decode(&e); err != nil {
		t.Fatalf("decode ARM envelope: %v", err)
	}
	return e
}

func TestOversizedBodyIs413ARMEnvelope(t *testing.T) {
	t.Parallel()
	ts := httptest.NewServer(mock.NewServer())
	defer ts.Close()

	big := bytes.Repeat([]byte("a"), (4<<20)+1)
	resp, err := http.Post(ts.URL+"/subscriptions/s/resourcegroups/rg?api-version=2021-04-01",
		"application/json", bytes.NewReader(big))
	if err != nil {
		t.Fatalf("POST: %v", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusRequestEntityTooLarge {
		t.Fatalf("status = %d, want 413", resp.StatusCode)
	}
	if code := decodeEnvelope(t, resp.Body).Error.Code; code != "RequestEntityTooLarge" {
		t.Fatalf("error.code = %q, want RequestEntityTooLarge", code)
	}
}

type failingBody struct{}

func (failingBody) Read([]byte) (int, error) { return 0, errors.New("connection reset") }
func (failingBody) Close() error             { return nil }

func TestUnreadableBodyIs400NotWrongStatus(t *testing.T) {
	t.Parallel()
	req := httptest.NewRequest(http.MethodPut, "/subscriptions/s/resourcegroups/rg", failingBody{})
	rec := httptest.NewRecorder()
	mock.NewServer().ServeHTTP(rec, req)

	if rec.Code != http.StatusBadRequest {
		t.Fatalf("status = %d, want 400", rec.Code)
	}
	if code := decodeEnvelope(t, rec.Body).Error.Code; code != "InvalidRequestContent" {
		t.Fatalf("error.code = %q, want InvalidRequestContent", code)
	}
}
