package integration

import (
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// TestClusterOptions sets every optional Cluster setting, checks that each one
// reaches the Cluster spec and the instance pods, and then removes them all again:
// unset settings are left out of the manifest, and removing them from an existing
// Cluster must work (PR #14: an explicit null is rejected by the CRD on update).
func TestClusterOptions(t *testing.T) {
	t.Parallel()
	ns := newNamespace(t, "opts")
	name := uniqueName("opts")
	s := newStack(t)

	full := baseCluster(name, ns, map[string]any{
		"instances":           2,
		"switchover_delay":    60,
		"priority_class_name": "cnpg-test-high",
		"affinity": map[string]any{
			"topology_key":           "topology.kubernetes.io/zone",
			"pod_anti_affinity_type": "required",
		},
		"resources": map[string]any{
			"requests": map[string]any{"memory": "256Mi", "cpu": "50m"},
			"limits":   map[string]any{"memory": "512Mi"},
		},
		"pod_monitor_labels": map[string]string{"release": "prometheus"},
	})
	vars := map[string]any{
		"cluster":   full,
		"labels":    map[string]string{"app": "options"},
		"databases": []any{db("app", "app_user", "password-app", nil)},
	}

	// --- 1. every option set (image_name follows in step 2) -------------------
	s.apply(vars)
	waitHealthy(t, ns, name, 2)

	t.Run("cluster spec", func(t *testing.T) {
		assert.Equal(t, "60", get(t, ns, clusterKind, name, "{.spec.switchoverDelay}"))
		assert.Equal(t, "cnpg-test-high", get(t, ns, clusterKind, name, "{.spec.priorityClassName}"))
		assert.Equal(t, "topology.kubernetes.io/zone", get(t, ns, clusterKind, name, "{.spec.affinity.topologyKey}"))
		assert.Equal(t, "required", get(t, ns, clusterKind, name, "{.spec.affinity.podAntiAffinityType}"))
		assert.Equal(t, "false", get(t, ns, clusterKind, name, "{.spec.monitoring.enablePodMonitor}"))
	})

	t.Run("instance pods", func(t *testing.T) {
		pods := strings.Fields(mustKubectl(t, "-n", ns, "get", "pods", "-l", "cnpg.io/cluster="+name+",cnpg.io/podRole=instance",
			"-o", "jsonpath={.items[*].metadata.name}"))
		require.Len(t, pods, 2)
		zones := map[string]bool{}
		for _, p := range pods {
			assert.Equal(t, "cnpg-test-high", get(t, ns, "pod", p, "{.spec.priorityClassName}"), p)
			assert.Equal(t, "512Mi", get(t, ns, "pod", p, `{.spec.containers[?(@.name=="postgres")].resources.limits.memory}`), p)
			node := get(t, ns, "pod", p, "{.spec.nodeName}")
			zones[get(t, "", "node", node, `{.metadata.labels.topology\.kubernetes\.io/zone}`)] = true
		}
		assert.Len(t, zones, 2, "required zone anti-affinity must put the instances in different zones: %v", zones)
	})

	t.Run("custom PodMonitor", func(t *testing.T) {
		assert.Equal(t, "prometheus", get(t, ns, "podmonitors.monitoring.coreos.com", name, "{.metadata.labels.release}"))
		assert.Equal(t, "options", get(t, ns, "podmonitors.monitoring.coreos.com", name, "{.metadata.labels.app}"))
		assert.Equal(t, name, get(t, ns, "podmonitors.monitoring.coreos.com", name, `{.spec.selector.matchLabels.cnpg\.io/cluster}`))
	})

	// --- 2. image_name pinned to the image the cluster already runs -----------
	image := get(t, ns, clusterKind, name, "{.status.image}")
	require.NotEmpty(t, image)
	full["image_name"] = image
	s.apply(vars)

	t.Run("image_name pinned without a rollout", func(t *testing.T) {
		assert.Equal(t, image, get(t, ns, clusterKind, name, "{.spec.imageName}"))
		time.Sleep(10 * time.Second)
		waitHealthy(t, ns, name, 2)
		assert.Equal(t, image, get(t, ns, clusterKind, name, "{.status.image}"))
	})

	// --- 3. failover keeps the configuration ----------------------------------
	t.Run("switchover", func(t *testing.T) {
		old := primaryPod(t, ns, name)
		var target string
		for _, p := range strings.Fields(mustKubectl(t, "-n", ns, "get", "pods", "-l", "cnpg.io/cluster="+name+",cnpg.io/podRole=instance",
			"-o", "jsonpath={.items[*].metadata.name}")) {
			if p != old {
				target = p
			}
		}
		require.NotEmpty(t, target)
		mustKubectl(t, "-n", ns, "patch", clusterKind, name, "--subresource=status", "--type=merge",
			"-p", `{"status":{"targetPrimary":"`+target+`"}}`)
		eventually(t, 5*time.Minute, "switchover to "+target, func() (bool, string) {
			cur := get(t, ns, clusterKind, name, "{.status.currentPrimary}")
			return cur == target, "currentPrimary=" + cur
		})
		waitHealthy(t, ns, name, 2)
		eventuallyLogin(t, ns, name, "app_user", "password-app", "app")
		s.requireNoChanges() // the operator's status changes must not show up as drift
	})

	// --- 4. every option removed again ----------------------------------------
	vars["cluster"] = baseCluster(name, ns, map[string]any{"instances": 2, "image_name": image})
	vars["labels"] = map[string]string{}
	s.apply(vars)
	waitHealthy(t, ns, name, 2)

	t.Run("options removed", func(t *testing.T) {
		assert.Equal(t, "", get(t, ns, clusterKind, name, "{.spec.priorityClassName}"))
		assert.Equal(t, "3600", get(t, ns, clusterKind, name, "{.spec.switchoverDelay}"), "CNPG default")
		assert.NotEqual(t, "required", get(t, ns, clusterKind, name, "{.spec.affinity.podAntiAffinityType}"))
		assert.Equal(t, "true", get(t, ns, clusterKind, name, "{.spec.monitoring.enablePodMonitor}"))
		eventually(t, 2*time.Minute, "custom PodMonitor replaced by CNPG's own", func() (bool, string) {
			l := get(t, ns, "podmonitors.monitoring.coreos.com", name, "{.metadata.labels.release}")
			return l == "", "release label=" + l
		})
		assert.Equal(t, "", get(t, ns, clusterKind, name, "{.metadata.labels.app}"))
	})

	// --- 5. image_name removed: CNPG falls back to its default, which is the
	// image pinned in step 2, so nothing rolls.
	vars["cluster"] = baseCluster(name, ns, map[string]any{"instances": 2})
	s.apply(vars)
	waitHealthy(t, ns, name, 2)
	assert.Equal(t, image, get(t, ns, clusterKind, name, "{.status.image}"),
		"removing image_name must leave the cluster on the operator default image")
}
