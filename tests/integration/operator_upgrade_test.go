package integration

import (
	"fmt"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// TestOperatorUpgrade upgrades CloudNativePG under a running cluster. It changes the
// operator for the whole kind cluster, so it only runs on request and alone:
//
//	CNPG_VERSION=1.30.3 make kind-up
//	make test-integration RUN=TestOperatorUpgrade OPERATOR_UPGRADE_TO=1.31.0
func TestOperatorUpgrade(t *testing.T) {
	to := os.Getenv("OPERATOR_UPGRADE_TO")
	if to == "" {
		t.Skip("OPERATOR_UPGRADE_TO not set")
	}
	operator := func() string {
		return get(t, "cnpg-system", "deployment", "cnpg-controller-manager", "{.spec.template.spec.containers[0].image}")
	}
	require.False(t, strings.HasSuffix(operator(), ":"+to), "the operator is already %s", to)

	ns := newNamespace(t, "opup")
	name := uniqueName("opup")
	s := newStack(t)
	vars := map[string]any{
		"cluster":   baseCluster(name, ns, map[string]any{"instances": 2}),
		"databases": []any{db("app", "app_user", "password-app", nil)},
		"backup":    s3Backup("plugin", nil),
	}
	s.apply(vars)
	waitHealthy(t, ns, name, 2)
	waitDatabaseApplied(t, ns, "app")
	mustPsql(t, ns, name, "app", "create table keep as select 42 as answer")
	image := get(t, ns, clusterKind, name, "{.status.image}")

	mustKubectl(t, "apply", "--server-side", "--force-conflicts", "-f",
		fmt.Sprintf("https://github.com/cloudnative-pg/cloudnative-pg/releases/download/v%s/cnpg-%s.yaml", to, to))
	mustKubectl(t, "-n", "cnpg-system", "rollout", "status", "deploy/cnpg-controller-manager", "--timeout=5m")
	require.True(t, strings.HasSuffix(operator(), ":"+to), operator())

	// The new operator replaces the instance manager in every pod: wait until each
	// one runs it, then for the cluster to settle.
	eventually(t, 10*time.Minute, "instances on operator "+to, func() (bool, string) {
		images := strings.Fields(mustKubectl(t, "-n", ns, "get", "pods", "-l", "cnpg.io/cluster="+name+",cnpg.io/podRole=instance",
			"-o", `jsonpath={.items[*].spec.initContainers[?(@.name=="bootstrap-controller")].image}`))
		n := 0
		for _, i := range images {
			if strings.HasSuffix(i, ":"+to) {
				n++
			}
		}
		return n == 2, strings.Join(images, " ")
	})
	waitHealthy(t, ns, name, 2)

	s.requireNoChanges() // new defaults of the operator must not show up as drift
	assert.Equal(t, image, get(t, ns, clusterKind, name, "{.status.image}"), "PostgreSQL must not be upgraded along")
	assert.Equal(t, "42", mustPsql(t, ns, name, "app", "select answer from keep"))
	eventuallyLogin(t, ns, name, "app_user", "password-app", "app")
	switchWAL(t, ns, name)
	backup(t, ns, name, "plugin")

	// And the module still manages it.
	vars["cluster"] = baseCluster(name, ns, map[string]any{"instances": 2, "postgresql_work_mem": "8MB"})
	s.apply(vars)
	eventuallySQL(t, ns, name, "postgres", "show work_mem", "8MB")
}
