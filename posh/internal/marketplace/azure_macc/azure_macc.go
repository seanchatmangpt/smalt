// Package azuremacc projects an offline-verified FMUM fossil into an Azure
// Marketplace private-offer plan document that draws down 100% against a
// customer's Microsoft Azure Consumption Commitment (MACC).
//
// External facts (verified 2026-11-29 against Microsoft Learn):
//   - Partner Center Product Ingestion API creates/configures/publishes
//     Microsoft Marketplace offers programmatically
//     (learn.microsoft.com/en-us/partner-center/marketplace-offers/product-ingestion-api).
//   - Private offers are created and managed programmatically via the
//     private-offers submission APIs
//     (learn.microsoft.com/en-us/partner-center/marketplace-offers/private-offers-api).
//   - The plan-level price/availability resource inside a private offer is
//     the Product Ingestion resource
//     `price-and-availability-private-offer-plan`
//     (learn.microsoft.com/en-us/partner-center/marketplace-offers/product-ingestion-api).
//
// UNKNOWN (deliberately not invented): the full submission-body field
// schema. This package emits the projected offer DOCUMENT; the finance
// admin fills the exact Partner Center submission fields from the live
// Product Ingestion schema when submitting out-of-band. Zero-egress law:
// this package performs no submission and imports no network package.
package azuremacc

import (
	"smalt.dev/posh/internal/marketplace"
	"time"
)

// ResourceTypePrivateOfferPlan is the Product Ingestion resource type for
// plan-level price and availability inside a private offer (Microsoft Learn,
// Product Ingestion API).
const ResourceTypePrivateOfferPlan = "price-and-availability-private-offer-plan"

// PrivateOfferPlanResource is the projected plan-level resource. Fields are
// grouped by authority:
//   - resourceType and SingleClickPurchaseEnabled are contract-pinned
//     (aleph-gap-26.11.30 PRD GAP-01: `singleClickPurchaseEnabled: true`).
//   - the remaining fields carry the operator's commercial terms from the
//     OfferSpec; the exact wire names of the Partner Center submission body
//     are UNKNOWN at authoring time and are finalized out-of-band.
type PrivateOfferPlanResource struct {
	ResourceType string `json:"resourceType"`
	// SingleClickPurchaseEnabled lets the customer accept the private offer
	// in one click, so the MACC drawdown needs no procurement round-trip
	// (PRD GAP-01 contract pin).
	SingleClickPurchaseEnabled bool `json:"singleClickPurchaseEnabled"`
	// MACCEligible documents that this offer's spend draws down the
	// customer's Microsoft Azure Consumption Commitment at 100%.
	MACCEligible bool   `json:"macc_eligible"`
	PlanID       string `json:"plan_id"`
	Rate         float64
	Currency     string
	TermMonths   int
	CustomerName string
}

// Project validates the fossil (structural identity; fmam_verify MUST have
// already verified the seal offline) and projects the Azure MACC private
// offer plan document.
func Project(fossil []byte, spec marketplace.OfferSpec) (*marketplace.OfferDocument, error) {
	body := PrivateOfferPlanResource{
		ResourceType:               ResourceTypePrivateOfferPlan,
		SingleClickPurchaseEnabled: true,
		MACCEligible:               true,
		PlanID:                     spec.PlanID,
		Rate:                       spec.Rate,
		Currency:                   spec.Currency,
		TermMonths:                 spec.TermMonths,
		CustomerName:               spec.CustomerName,
	}
	emit := spec.EmitTimeUtc
	if emit.IsZero() {
		emit = time.Now()
	}
	return marketplace.Project(fossil, spec, body)
}
