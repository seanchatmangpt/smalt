package membrane_test

import (
	"context"
	"encoding/json"
	"strings"
	"testing"

	"smalt.dev/posh/internal/court"
	"smalt.dev/posh/internal/membrane"
	"smalt.dev/posh/internal/receipt"
)

func TestApplyTenantConfigReceiptVerifiesAgainstFixturePayload(t *testing.T) {
	env := membrane.NewSmaltTestEnvironment()
	fixture := membrane.TenantStateFixture{TenantID: "t1", WorkspaceID: "ws-77", ResourceGroup: "rg1", VNetID: "v1"}

	r, err := env.ApplyTenantConfig(context.Background(), fixture)
	if err != nil {
		t.Fatalf("apply: %v", err)
	}
	payload, _ := json.Marshal(fixture)
	ok, err := receipt.VerifyTurnstile(r.BLAKE3Hash, "arm.apply.tenant", r.Timestamp, payload)
	if err != nil || !ok {
		t.Fatalf("receipt does not verify over fixture payload: ok=%v err=%v", ok, err)
	}
	tampered := fixture
	tampered.TenantID = "t2"
	tp, _ := json.Marshal(tampered)
	if ok, _ := receipt.VerifyTurnstile(r.BLAKE3Hash, "arm.apply.tenant", r.Timestamp, tp); ok {
		t.Fatal("receipt verified over a tampered fixture")
	}
	if !strings.HasPrefix(r.ReceiptID, "rcpt-ws-77-") {
		t.Fatalf("unexpected receipt id %q", r.ReceiptID)
	}
}

func TestBlobRetentionPolicyProvisionAndLookup(t *testing.T) {
	ctx := context.Background()
	env := membrane.NewSmaltTestEnvironment()

	if _, err := env.GetBlobManagementPolicy(ctx, "rg1", "acct"); err == nil {
		t.Fatal("expected error for unprovisioned account")
	}
	if err := env.ProvisionBlobAccountWithRetention(ctx, "rg1", "acct"); err != nil {
		t.Fatalf("provision: %v", err)
	}
	p, err := env.GetBlobManagementPolicy(ctx, "rg1", "acct")
	if err != nil {
		t.Fatalf("get policy: %v", err)
	}
	if len(p.Rules) != 1 || p.Rules[0].Definition.Actions.BaseBlob.Delete.DaysAfterModificationGreaterThan != 14 {
		t.Fatalf("unexpected policy: %+v", p)
	}
	if _, err := env.GetBlobManagementPolicy(ctx, "rg2", "acct"); err == nil {
		t.Fatal("policy leaked across resource groups")
	}
}

func TestSIEMEventPublishAndDrain(t *testing.T) {
	ctx := context.Background()
	env := membrane.NewSmaltTestEnvironment()

	if _, err := env.DrainEventHubPartition(ctx, "rg", "ns", "audit-events"); err == nil {
		t.Fatal("expected error draining empty partition")
	}

	evt := map[string]string{"action": "login", "user": "u1"}
	r, err := env.PublishAuditedSIEMEvent(ctx, "rg", "ns", "ws-1", evt)
	if err != nil {
		t.Fatalf("publish: %v", err)
	}
	msgs, err := env.DrainEventHubPartition(ctx, "rg", "ns", "audit-events")
	if err != nil || len(msgs) != 1 {
		t.Fatalf("drain: msgs=%d err=%v", len(msgs), err)
	}
	if got := msgs[0].Properties["TurnstileReceipt"]; got != r.BLAKE3Hash {
		t.Fatalf("stored receipt %q != returned %q", got, r.BLAKE3Hash)
	}
	if msgs[0].Properties["WorkspaceID"] != "ws-1" {
		t.Fatalf("workspace property = %q", msgs[0].Properties["WorkspaceID"])
	}
	ok, err := receipt.VerifyTurnstile(r.BLAKE3Hash, "siem.event.audit", r.Timestamp, msgs[0].Body)
	if err != nil || !ok {
		t.Fatalf("stored body does not verify against receipt: ok=%v err=%v", ok, err)
	}
}

func TestSIEMPublishRejectsUnmarshalableEvent(t *testing.T) {
	env := membrane.NewSmaltTestEnvironment()
	if _, err := env.PublishAuditedSIEMEvent(context.Background(), "rg", "ns", "ws", make(chan int)); err == nil {
		t.Fatal("expected marshal error")
	}
	if _, err := env.DrainEventHubPartition(context.Background(), "rg", "ns", "audit-events"); err == nil {
		t.Fatal("failed publish must not enqueue a message")
	}
}

func TestKeyVaultSecretRoundTripAndCaseInsensitiveVault(t *testing.T) {
	ctx := context.Background()
	env := membrane.NewSmaltTestEnvironment()

	if _, err := env.GetSecret(ctx, "vault", "missing"); err == nil {
		t.Fatal("expected not-found error")
	}
	r, err := env.PutSecret(ctx, "MyVault", "db-pass", "s3cret")
	if err != nil {
		t.Fatalf("put: %v", err)
	}
	got, err := env.GetSecret(ctx, "myvault", "db-pass")
	if err != nil || got != "s3cret" {
		t.Fatalf("get = %q, %v", got, err)
	}
	ok, err := receipt.VerifyTurnstile(r.BLAKE3Hash, "kv7.put.secret", r.Timestamp, []byte("myvault/db-pass:s3cret"))
	if err != nil || !ok {
		t.Fatalf("put receipt does not verify: ok=%v err=%v", ok, err)
	}
	if _, err := env.GetSecret(ctx, "myvault", "DB-PASS"); err == nil {
		t.Fatal("secret names must be case-sensitive")
	}
}

func TestEvaluateGroundTruthReportsAllDivergenceKinds(t *testing.T) {
	env := membrane.NewSmaltTestEnvironment()
	ctx := context.Background()

	same := map[string]string{"a": "1", "b": "2"}
	if ok, div := env.EvaluateGroundTruth(ctx, "run", same, map[string]string{"a": "1", "b": "2"}); !ok || len(div) != 0 {
		t.Fatalf("identical maps diverged: %v", div)
	}

	ok, div := env.EvaluateGroundTruth(ctx, "run", map[string]string{"a": "1", "b": "2"}, map[string]string{"a": "9", "c": "3"})
	if ok || len(div) != 3 {
		t.Fatalf("want 3 divergences, got ok=%v %v", ok, div)
	}
	joined := strings.Join(div, "|")
	for _, want := range []string{"value mismatch for a", "missing key: b", "unexpected key: c"} {
		if !strings.Contains(joined, want) {
			t.Fatalf("divergences %q missing %q", joined, want)
		}
	}
}

func TestRunGuardFenceRefusesDirtyConfigAndPassesClean(t *testing.T) {
	env := membrane.NewSmaltTestEnvironment()
	ctx := context.Background()

	res, err := env.RunGuardFence(ctx, []byte(`{"backend_state":"remote"}`))
	if err != nil || res.AndonStatus != court.AndonGreen || res.ExitCode != 0 {
		t.Fatalf("clean config refused: %+v err=%v", res, err)
	}

	res, err = env.RunGuardFence(ctx, []byte(`{"auth_secret":"hardcoded_bearer_token"}`))
	if err == nil || res == nil || res.AndonStatus != court.AndonRed || res.ExitCode != 1 {
		t.Fatalf("dirty config admitted: %+v err=%v", res, err)
	}
	joined := strings.Join(res.Violations, ",")
	for _, want := range []string{"RULE_FAIL_CLOSED_HARDCODED_TOKEN", "RULE_FAIL_CLOSED_BACKEND_STRIPPED"} {
		if !strings.Contains(joined, want) {
			t.Fatalf("violations %q missing %s", joined, want)
		}
	}

	res, err = env.RunGuardFence(ctx, []byte(`not json`))
	if err == nil || res == nil || !strings.Contains(strings.Join(res.Violations, ","), "RULE_FAIL_CLOSED_SYNTAX_DEFECT") {
		t.Fatalf("syntax defect not refused: %+v err=%v", res, err)
	}
}

func TestSimulatePacketRefusesUnregisteredVNets(t *testing.T) {
	env := membrane.NewSmaltTestEnvironment()
	ctx := context.Background()
	if _, err := env.ApplyTenantConfig(ctx, membrane.TenantStateFixture{TenantID: "a", WorkspaceID: "w", ResourceGroup: "rg", VNetID: "va"}); err != nil {
		t.Fatal(err)
	}
	if resp := env.SimulatePacket(ctx, "va", "ghost"); resp.StatusCode != 403 {
		t.Fatalf("unregistered destination admitted: %d", resp.StatusCode)
	}
	if resp := env.SimulatePacket(ctx, "ghost", "va"); resp.StatusCode != 403 {
		t.Fatalf("unregistered source admitted: %d", resp.StatusCode)
	}
	if _, err := env.GetContainerAppState(ctx, "rg", "no-app"); err == nil {
		t.Fatal("expected not-found for undeployed app")
	}
}
