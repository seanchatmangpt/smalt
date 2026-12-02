package awsedp

import (
	"encoding/json"
	"strings"
	"testing"
	"time"

	"smalt.dev/posh/internal/marketplace"
)

func syntheticFossil() []byte {
	f := make([]byte, marketplace.FMUMLen)
	copy(f, "FMUM")
	return f
}

func TestProjectAwsEdpPrivateOffer(t *testing.T) {
	spec := marketplace.OfferSpec{
		Marketplace:  marketplace.AwsEdp,
		Product:      "Kudzu",
		PlanID:       "kudzu-edp-flat-12m",
		Rate:         750.00,
		Currency:     "USD",
		TermMonths:   12,
		CustomerName: "Contoso Ltd",
		EmitTimeUtc:  time.Date(2026, 11, 29, 0, 0, 0, 0, time.UTC),
	}

	doc, err := Project(syntheticFossil(), spec)
	if err != nil {
		t.Fatalf("valid projection refused: %v", err)
	}

	raw, err := json.Marshal(doc.Body)
	if err != nil {
		t.Fatalf("marshal body: %v", err)
	}
	s := string(raw)
	for _, want := range []string{
		`"offer_type":"private_offer"`,
		`"edp_drawdown_eligible":true`,
	} {
		if !strings.Contains(s, want) {
			t.Fatalf("projected body missing %s: %s", want, s)
		}
	}
}

func TestProjectRefusesMutatedFossil(t *testing.T) {
	spec := marketplace.OfferSpec{Marketplace: marketplace.AwsEdp, EmitTimeUtc: time.Now()}

	// Falsifier: a long fossil must refuse, never project.
	if _, err := Project(make([]byte, marketplace.FMUMLen+1), spec); err == nil {
		t.Fatalf("long fossil projected; structural gate vacuous")
	}
	// Falsifier: an empty fossil must refuse.
	if _, err := Project(nil, spec); err == nil {
		t.Fatalf("empty fossil projected; structural gate vacuous")
	}
}
