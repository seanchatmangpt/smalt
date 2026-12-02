package azuremacc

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

func TestProjectAzureMaccPrivateOfferPlan(t *testing.T) {
	spec := marketplace.OfferSpec{
		Marketplace:  marketplace.AzureMacc,
		Product:      "Aleph Enterprise",
		PlanID:       "aleph-enterprise-flat-12m",
		Rate:         1000.00,
		Currency:     "USD",
		TermMonths:   12,
		CustomerName: "Contoso Ltd",
		EmitTimeUtc:  time.Date(2026, 11, 29, 0, 0, 0, 0, time.UTC),
	}

	doc, err := Project(syntheticFossil(), spec)
	if err != nil {
		t.Fatalf("valid projection refused: %v", err)
	}
	if doc.Marketplace != marketplace.AzureMacc || doc.Body == nil {
		t.Fatalf("wrong document shell: %+v", doc)
	}

	raw, err := json.Marshal(doc.Body)
	if err != nil {
		t.Fatalf("marshal body: %v", err)
	}
	s := string(raw)
	for _, want := range []string{
		`"resourceType":"price-and-availability-private-offer-plan"`,
		`"singleClickPurchaseEnabled":true`,
		`"macc_eligible":true`,
	} {
		if !strings.Contains(s, want) {
			t.Fatalf("projected body missing %s: %s", want, s)
		}
	}
}

func TestProjectRefusesMutatedFossil(t *testing.T) {
	spec := marketplace.OfferSpec{Marketplace: marketplace.AzureMacc, EmitTimeUtc: time.Now()}

	// Falsifier: a short fossil must refuse, never project.
	if _, err := Project(make([]byte, marketplace.FMUMLen-1), spec); err == nil {
		t.Fatalf("short fossil projected; structural gate vacuous")
	}
	// Falsifier: a wrong-magic fossil must refuse.
	bad := syntheticFossil()
	bad[1] = 'Q'
	if _, err := Project(bad, spec); err == nil {
		t.Fatalf("wrong-magic fossil projected; structural gate vacuous")
	}
}
