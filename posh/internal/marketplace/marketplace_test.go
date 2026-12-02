package marketplace

import (
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// syntheticFossil is a TEST INPUT ONLY: a structurally valid 280-byte buffer
// with the FMUM magic prefix. Real fossils come exclusively from the local
// 0x0404 OCEL drain of a running wafer.
func syntheticFossil() []byte {
	f := make([]byte, FMUMLen)
	copy(f, fmumMagic[:])
	return f
}

func TestValidateFossilAcceptsExactShape(t *testing.T) {
	if err := ValidateFossil(syntheticFossil()); err != nil {
		t.Fatalf("valid fossil refused: %v", err)
	}
}

func TestValidateFossilRefusals(t *testing.T) {
	cases := []struct {
		name   string
		mutate func() []byte
	}{
		{"short", func() []byte { return make([]byte, FMUMLen-1) }},
		{"long", func() []byte { return make([]byte, FMUMLen+1) }},
		{"empty", func() []byte { return nil }},
		{"wrong magic", func() []byte {
			f := syntheticFossil()
			f[0] = 'X'
			return f
		}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if err := ValidateFossil(tc.mutate()); err == nil {
				t.Fatalf("mutated fossil (%s) was accepted; gate is vacuous", tc.name)
			}
		})
	}
}

func TestFossilDigestBindsExactBytes(t *testing.T) {
	good := syntheticFossil()
	d1 := FossilDigestHex(good)
	d2 := FossilDigestHex(append([]byte{}, good...))
	if d1 != d2 {
		t.Fatalf("digest unstable across identical inputs")
	}

	// CTQ-G01 falsifier mirrored: a 1-bit tamper MUST change the digest the
	// acceptance binds. (Cryptographic REFUSAL of the tamper is fmam_verify's
	// court; this layer's duty is to never bind the wrong bytes silently.)
	tampered := append([]byte{}, good...)
	tampered[100] ^= 0x01
	if FossilDigestHex(tampered) == d1 {
		t.Fatalf("1-bit tamper produced the same digest; projection would bind the wrong fossil")
	}
}

func TestProjectRefusesNilBodyAndBadFossil(t *testing.T) {
	spec := OfferSpec{Marketplace: AzureMacc, Product: "Aleph Enterprise", EmitTimeUtc: time.Now()}

	if _, err := Project(syntheticFossil()[1:], spec, struct{}{}); err == nil {
		t.Fatalf("short fossil accepted by Project")
	}
	if _, err := Project(syntheticFossil(), spec, nil); err == nil {
		t.Fatalf("nil body accepted by Project; empty offer would be indistinguishable from a real one")
	}
}

// bannedImports are the network paths the zero-egress law forbids anywhere
// under this package tree.
var bannedImports = []string{"net", "net/http", "net/url", "crypto/tls"}

// TestNoNetworkImports is the mechanical zero-egress gate: no file under
// internal/marketplace (including both face packages) may import a network
// package. This is the compile-time twin of PRD CTQ-G01's
// "Connection-Allowlist: ()".
func TestNoNetworkImports(t *testing.T) {
	roots := []string{".", "azure_macc", "aws_edp"}
	for _, root := range roots {
		entries, err := os.ReadDir(root)
		if err != nil {
			t.Fatalf("read %s: %v", root, err)
		}
		for _, e := range entries {
			name := e.Name()
			if !strings.HasSuffix(name, ".go") || strings.HasSuffix(name, "_test.go") {
				continue
			}
			path := filepath.Join(root, name)
			assertNoBannedImports(t, path)
		}
	}
}

// TestNoNetworkImportsDetectorIsNotVacuous proves the detector fires: it
// parses a synthesized violating source and must flag it. No violating file
// ever exists on disk — the mutation lives only in this test.
func TestNoNetworkImportsDetectorIsNotVacuous(t *testing.T) {
	violating := "package x\n\nimport \"net/http\"\n\nvar _ = http.DefaultClient\n"
	fset := token.NewFileSet()
	f, err := parser.ParseFile(fset, "synthetic_violation.go", violating, parser.ImportsOnly)
	if err != nil {
		t.Fatalf("parse synthetic: %v", err)
	}
	if !importsBanned(f) {
		t.Fatalf("detector missed a real net/http import; gate is vacuous")
	}
}

func assertNoBannedImports(t *testing.T, path string) {
	t.Helper()
	fset := token.NewFileSet()
	f, err := parser.ParseFile(fset, path, nil, parser.ImportsOnly)
	if err != nil {
		t.Fatalf("parse %s: %v", path, err)
	}
	if importsBanned(f) {
		t.Fatalf("%s imports a banned network package; zero-egress law breached", path)
	}
}

func importsBanned(f *ast.File) bool {
	for _, imp := range f.Imports {
		p := strings.Trim(imp.Path.Value, `"`)
		for _, banned := range bannedImports {
			if p == banned {
				return true
			}
		}
	}
	return false
}
