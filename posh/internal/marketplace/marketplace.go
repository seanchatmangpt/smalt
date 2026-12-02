// Package marketplace projects an offline-verified 280-byte FMUM sealed-meter
// fossil into hyperscaler private-offer entitlement documents
// (aleph-gap-26.11.30 GAP-01).
//
// Zero-egress law (PRD CTQ-G01): settlement is 100% offline. This package
// imports NO network package — enforced mechanically by
// TestNoNetworkImports (anti-vacuity leg included) — and every emitted
// OfferDocument carries the fossil's SHA-256 digest so the acceptance the
// finance admin signs binds the exact fossil bytes.
//
// Layering (charter docs/jira/v26.10.31/00-charter.md): vendor faces live in
// posh, never in the smalt core; posh stays stateless and disposable. This
// package is a pure projection: fossil bytes in, document out, no sockets,
// no state, no clock dependency beyond the caller-supplied emit time.
//
// Cryptographic verification of the fossil (BLAKE3 chain +
// fmam-meter-seal-v1 seal) belongs to fmam_verify and MUST have passed
// before this package is invoked; ValidateFossil checks only structural
// identity (length and magic), and is deliberately NOT a signature check.
package marketplace

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"time"
)

// FMUMLen is the canonical FMUM sealed-meter-witness length in bytes
// (fmam crates/fmam-core/src/usage_meter.rs: FMUM_LEN = 280).
const FMUMLen = 280

// fmumMagic is the FMUM magic prefix
// (fmam crates/fmam-core/src/usage_meter.rs: FMUM_MAGIC = "FMUM").
var fmumMagic = [4]byte{'F', 'M', 'U', 'M'}

// Marketplace discriminates the two contracted hyperscaler faces.
type Marketplace string

const (
	// AzureMacc is the Azure Marketplace face (MACC drawdown via Partner
	// Center Product Ingestion private offers).
	AzureMacc Marketplace = "azure_macc"
	// AwsEdp is the AWS Marketplace face (EDP-eligible private offers).
	AwsEdp Marketplace = "aws_edp"
)

// OfferSpec is the finance admin's flat-rate entitlement input. Commercial
// terms are operator decisions; they are never derived from the fossil.
type OfferSpec struct {
	// Marketplace selects the face package (azure_macc / aws_edp).
	Marketplace Marketplace
	// Product is the entitlement product name (e.g. "Aleph Enterprise").
	Product string
	// PlanID is the offer plan identifier on the marketplace face.
	PlanID string
	// Rate is the flat contract rate for the term.
	Rate float64
	// Currency is the ISO 4217 code.
	Currency string
	// TermMonths is the fixed term (committed spend is NOT abolished by the
	// EU Data Act switching-fee ban; see PRD GAP-01).
	TermMonths int
	// CustomerName is the buying entity of record.
	CustomerName string
	// EmitTimeUtc is the projection timestamp (caller-supplied; this
	// package reads no wall clock of its own).
	EmitTimeUtc time.Time
}

// OfferDocument is the projected offline entitlement document. It is the
// INPUT the finance admin submits out-of-band (Azure Partner Center Product
// Ingestion; AWS Marketplace Management Portal) — never a runtime call, and
// never emitted from inside the wafer.
type OfferDocument struct {
	Marketplace  Marketplace `json:"marketplace"`
	Product      string      `json:"product"`
	PlanID       string      `json:"plan_id"`
	FossilDigest string      `json:"fossil_digest_sha256"`
	FossilLen    int         `json:"fossil_len_bytes"`
	ProjectedUtc string      `json:"projected_utc"`
	// Body is the face-specific payload (azure_macc / aws_edp package).
	Body interface{} `json:"body"`
}

// ErrFossil is a typed structural refusal; nothing silent.
var ErrFossil = errors.New("fmum fossil structurally invalid")

// ValidateFossil checks structural identity only: exact 280-byte length and
// the FMUM magic prefix. A 1-bit tamper is NOT detectable here — tamper
// detection is fmam_verify's BLAKE3-chain/seal court (PRD CTQ-G01 falsifier:
// "1-bit FMUM tamper accepted" is a VERIFY-layer violation, not a projection
// one). Every OfferDocument therefore carries the fossil digest for the
// out-of-band acceptance to bind.
func ValidateFossil(fossil []byte) error {
	if len(fossil) != FMUMLen {
		return fmt.Errorf("%w: length %d, want %d", ErrFossil, len(fossil), FMUMLen)
	}
	if len(fossil) < len(fmumMagic) || fossil[0] != fmumMagic[0] || fossil[1] != fmumMagic[1] ||
		fossil[2] != fmumMagic[2] || fossil[3] != fmumMagic[3] {
		return fmt.Errorf("%w: missing FMUM magic prefix", ErrFossil)
	}
	return nil
}

// FossilDigestHex is the SHA-256 of the exact fossil bytes, the binding
// identity carried into every projected document.
func FossilDigestHex(fossil []byte) string {
	sum := sha256.Sum256(fossil)
	return hex.EncodeToString(sum[:])
}

// Project validates the fossil and builds the face-agnostic document shell;
// the face package fills Body. Requiring a non-nil body keeps an empty
// projection from being mistaken for a real offer.
func Project(fossil []byte, spec OfferSpec, body interface{}) (*OfferDocument, error) {
	if err := ValidateFossil(fossil); err != nil {
		return nil, err
	}
	if body == nil {
		return nil, errors.New("marketplace: face body is nil; refusing empty projection")
	}
	return &OfferDocument{
		Marketplace:  spec.Marketplace,
		Product:      spec.Product,
		PlanID:       spec.PlanID,
		FossilDigest: FossilDigestHex(fossil),
		FossilLen:    len(fossil),
		ProjectedUtc: spec.EmitTimeUtc.UTC().Format(time.RFC3339),
		Body:         body,
	}, nil
}
