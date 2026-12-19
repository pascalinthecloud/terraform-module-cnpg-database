package integration

import (
	"os"
	"os/exec"
	"strings"
	"testing"

	"github.com/gruntwork-io/terratest/modules/terraform/v2"
	"github.com/stretchr/testify/require"
)

// TestUpgradeFromLastRelease applies the last released version of the module, then
// switches the same state to the code under test. The plan must be empty: a minor
// release promises that existing clusters see no change.
//
// PREVIOUS_RELEASE overrides the release (default: the highest v* tag in the repo).
// Set ALLOW_UPGRADE_DIFF=1 for a release that changes existing objects on purpose;
// the plan is still printed.
func TestUpgradeFromLastRelease(t *testing.T) {
	t.Parallel()
	prev := os.Getenv("PREVIOUS_RELEASE")
	if prev == "" {
		out, err := exec.Command("git", "-C", repoRoot, "tag", "--list", "v*", "--sort=-v:refname").Output()
		require.NoError(t, err)
		tags := strings.Fields(string(out))
		if len(tags) == 0 {
			t.Skip("no release tag found (fetch tags, or set PREVIOUS_RELEASE)")
		}
		prev = tags[0]
	}
	t.Logf("upgrading from %s", prev)

	ns := newNamespace(t, "upg")
	name := uniqueName("upg")
	s := newStack(t)

	// Settings every release since v0.2 understands.
	vars := map[string]any{
		"cluster": baseCluster(name, ns, map[string]any{"instances": 2}),
		"labels":  map[string]string{"app": "upgrade"},
		"databases": []any{
			db("app", "app_user", "password-app", nil),
			db("other", "other_user", "password-other", map[string]any{"pg_database_name": "other_db"}),
		},
		"backup": s3Backup("plugin", map[string]any{"create_scheduled_backup": true}),
	}

	s.setSource("git::https://github.com/pascalinthecloud/terraform-module-cnpg-database.git?ref=" + prev)
	s.apply(vars)
	waitHealthy(t, ns, name, 2)

	s.setSource(moduleSourceLocal(t, s.dir))
	s.writeVars(vars)
	require.NoError(t, s.init())

	if os.Getenv("ALLOW_UPGRADE_DIFF") == "1" {
		out, _ := terraform.PlanContextE(t, s.ctx, s.opts)
		t.Logf("plan after the upgrade from %s:\n%s", prev, out)
		return
	}
	s.requireNoChanges()
}
