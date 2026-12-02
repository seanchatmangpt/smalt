// Package awsedp projects an offline-verified FMUM fossil into an AWS
// Marketplace private-offer document whose spend draws down a customer's
// AWS committed spend (Enterprise Discount Program / Private Pricing Addendum).
//
// External facts (verified 2026-11-29):
//   - AWS Marketplace private offers let sellers and buyers negotiate custom
//     pricing and EULA terms
//     (aws.amazon.com/marketplace — Private Offers).
//   - Purchases of eligible third-party products via AWS Marketplace count
//     toward a customer's committed-spend program (EDP/PPA), subject to the
//     program's eligibility rules
//     (docs.aws.amazon.com/marketplace — Buyer FAQ).
//
// UNKNOWN (deliberately not invented): AWS private-offer submission has no
// publicly documented seller automation API verified at authoring time;
// submission is out-of-band via the AWS Marketplace Management Portal by the
// finance admin. The zero-egress law wants exactly this: no runtime egress,
// and the offer document is the offline artifact. The widely-quoted "25% of
// commit" cap for Marketplace drawdown is third-party folklore, not AWS
// documentation, and is deliberately NOT modeled here.
package awsedp

import (
	"smalt.dev/posh/internal/marketplace"
	"time"
)

// OfferTypePrivateOffer marks the projected document as a negotiated private
// offer (custom pricing/terms), as distinct from a public list-price listing.
const OfferTypePrivateOffer = "private_offer"

// PrivateOfferDocument is the AWS-face offer body.
type PrivateOfferDocument struct {
	OfferType string `json:"offer_type"`
	// EDPDrawdownEligible documents that the offer's spend applies toward
	// the customer's AWS committed spend program, per the AWS Marketplace
	// Buyer FAQ's eligibility rules.
	EDPDrawdownEligible bool   `json:"edp_drawdown_eligible"`
	PlanID              string `json:"plan_id"`
	Rate                float64
	Currency            string
	TermMonths          int
	CustomerName        string
}

// Project validates the fossil (structural identity; fmam_verify MUST have
// already verified the seal offline) and projects the AWS EDP private-offer
// document.
func Project(fossil []byte, spec marketplace.OfferSpec) (*marketplace.OfferDocument, error) {
	body := PrivateOfferDocument{
		OfferType:           OfferTypePrivateOffer,
		EDPDrawdownEligible: true,
		PlanID:              spec.PlanID,
		Rate:                spec.Rate,
		Currency:            spec.Currency,
		TermMonths:          spec.TermMonths,
		CustomerName:        spec.CustomerName,
	}
	emit := spec.EmitTimeUtc
	if emit.IsZero() {
		emit = time.Now()
	}
	return marketplace.Project(fossil, spec, body)
}
