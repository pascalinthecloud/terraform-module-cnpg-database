// Package integration runs the module against a real Kubernetes cluster with
// CloudNativePG installed (see tests/kind/up.sh). Each test builds its own root
// configuration in a temp dir, applies it in its own namespace, checks the result in
// Kubernetes and in PostgreSQL, and requires a plan without changes after every apply.
package integration

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/gruntwork-io/terratest/modules/core/v2/random"
	"github.com/gruntwork-io/terratest/modules/terraform/v2"
	"github.com/stretchr/testify/require"
)

// Settings of the test environment, from the environment (see the Makefile).
var (
	repoRoot    string
	kubeconfig  string // KIND_KUBECONFIG, default .kind/kubeconfig
	tfBinary    string // TF_BINARY, default terraform if it runs, else tofu
	cnpgVersion string // CNPG_VERSION, informational (for skips and logs)
	// KUBERNETES_PROVIDER_VERSION, a version constraint; default: the newest release
	providerVersion string
	keepOnFail      bool // KEEP_ON_FAILURE=1 leaves namespaces and state of failed tests
)

// In-cluster S3 endpoint and credentials of tests/kind/manifests/s3.yaml.
const (
	s3Endpoint  = "http://s3.s3.svc.cluster.local:9000"
	s3Bucket    = "backups"
	s3AccessKey = "test-access-key"
	s3SecretKey = "test-secret-key"
)

func TestMain(m *testing.M) {
	_, file, _, _ := runtime.Caller(0)
	repoRoot = filepath.Clean(filepath.Join(filepath.Dir(file), "..", ".."))

	kubeconfig = os.Getenv("KIND_KUBECONFIG")
	if kubeconfig == "" {
		kubeconfig = filepath.Join(repoRoot, ".kind", "kubeconfig")
	}
	if _, err := os.Stat(kubeconfig); err != nil {
		fmt.Fprintf(os.Stderr, "kubeconfig %s not found: run `make kind-up` first (or set KIND_KUBECONFIG)\n", kubeconfig)
		os.Exit(1)
	}

	tfBinary = os.Getenv("TF_BINARY")
	if tfBinary == "" {
		tfBinary = "tofu"
		if exec.Command("terraform", "version").Run() == nil {
			tfBinary = "terraform"
		}
	}
	cnpgVersion = os.Getenv("CNPG_VERSION")
	if providerVersion = os.Getenv("KUBERNETES_PROVIDER_VERSION"); providerVersion == "" {
		providerVersion = ">= 2.8"
	}
	keepOnFail = os.Getenv("KEEP_ON_FAILURE") == "1"

	fmt.Printf("integration tests: binary=%s cnpg=%s kubeconfig=%s\n", tfBinary, cnpgVersion, kubeconfig)
	if out, err := fillPluginCache(); err != nil {
		fmt.Fprintf(os.Stderr, "downloading the kubernetes provider failed: %v\n%s\n", err, out)
		os.Exit(1)
	}
	os.Exit(m.Run())
}

func pluginCacheDir() string { return filepath.Join(repoRoot, ".kind", "plugin-cache") }

// fillPluginCache downloads the provider once, before the parallel tests start. The
// plugin cache is not safe for concurrent writes: on an empty cache, as on a new CI
// runner, one init reads the provider while another is still writing it and fails
// with a checksum mismatch.
func fillPluginCache() (string, error) {
	if err := os.MkdirAll(pluginCacheDir(), 0o755); err != nil {
		return "", err
	}
	dir, err := os.MkdirTemp("", "cnpg-module-init-")
	if err != nil {
		return "", err
	}
	defer os.RemoveAll(dir)
	config := fmt.Sprintf(`terraform {
  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = %q
    }
  }
}
`, providerVersion)
	if err := os.WriteFile(filepath.Join(dir, "main.tf"), []byte(config), 0o644); err != nil {
		return "", err
	}
	cmd := exec.Command(tfBinary, "init", "-input=false", "-no-color")
	cmd.Dir = dir
	cmd.Env = append(os.Environ(), "TF_PLUGIN_CACHE_DIR="+pluginCacheDir(), "TF_PLUGIN_CACHE_MAY_BREAK_DEPENDENCY_LOCK_FILE=true")
	out, err := cmd.CombinedOutput()
	return string(out), err
}

// ---------------------------------------------------------------------------
// Terraform stacks
// ---------------------------------------------------------------------------

// stack is one root configuration that calls the module, with its own state.
type stack struct {
	t    *testing.T
	dir  string
	opts *terraform.Options
	ctx  context.Context
}

// moduleSourceLocal is the module under test, as a path relative to the stack dir.
func moduleSourceLocal(t *testing.T, dir string) string {
	rel, err := filepath.Rel(dir, repoRoot)
	require.NoError(t, err)
	return "./" + filepath.ToSlash(rel)
}

const rootConfig = `terraform {
  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = %q
    }
  }
}

# Configured from KUBE_CONFIG_PATH (the kind cluster), set by the test.
provider "kubernetes" {}

variable "databases" {
  type      = any
  default   = []
  sensitive = true
}
variable "cluster" {
  type    = any
  default = {}
}
variable "labels" {
  type    = map(string)
  default = {}
}
variable "backup" {
  type      = any
  default   = {}
  sensitive = true
}
variable "recovery" {
  type      = any
  default   = {}
  sensitive = true
}

module "db" {
  source    = %q
  databases = var.databases
  cluster   = var.cluster
  labels    = var.labels
  backup    = var.backup
  recovery  = var.recovery
}

output "connection_secret_names" {
  value = module.db.connection_secret_names
}
output "password_secret_names" {
  value = module.db.password_secret_names
}
output "connection_host" {
  value = module.db.connection_host
}
output "backup_object_store_name" {
  value = module.db.backup_object_store_name
}
output "recovery_credentials_secret_name" {
  value = module.db.recovery_credentials_secret_name
}
`

// newStack creates a root configuration in a temp dir. The stack is destroyed when
// the test ends (kept with KEEP_ON_FAILURE=1 if the test failed).
func newStack(t *testing.T) *stack {
	t.Helper()
	dir := t.TempDir()
	if keepOnFail {
		// t.TempDir is removed even on failure; use a dir that survives.
		var err error
		dir, err = os.MkdirTemp("", "cnpg-module-"+sanitize(t.Name())+"-")
		require.NoError(t, err)
	}
	s := &stack{t: t, dir: dir, ctx: context.Background()}
	s.setSource(moduleSourceLocal(t, dir))

	s.opts = &terraform.Options{
		TerraformDir:    dir,
		TerraformBinary: tfBinary,
		NoColor:         true,
		EnvVars: map[string]string{
			"KUBE_CONFIG_PATH":    kubeconfig,
			"TF_PLUGIN_CACHE_DIR": pluginCacheDir(),
			"TF_IN_AUTOMATION":    "1",
			"TF_PLUGIN_CACHE_MAY_BREAK_DEPENDENCY_LOCK_FILE": "true",
		},
		VarFiles: []string{filepath.Join(dir, "test.tfvars.json")},
		// Webhooks of a just-started operator, and the plugin's object store, can
		// refuse a request briefly.
		RetryableTerraformErrors: map[string]string{
			"failed calling webhook":    "admission webhook not reachable yet",
			"connection refused":        "API server or webhook not reachable",
			"context deadline exceeded": "API server slow",
		},
		MaxRetries:         3,
		TimeBetweenRetries: 10 * time.Second,
	}

	t.Cleanup(func() {
		if t.Failed() && keepOnFail {
			t.Logf("KEEP_ON_FAILURE: state kept in %s", dir)
			return
		}
		if _, err := os.Stat(filepath.Join(dir, "test.tfvars.json")); err != nil {
			return // never applied
		}
		if _, err := terraform.DestroyContextE(t, s.ctx, s.opts); err != nil {
			t.Errorf("destroy failed: %v", err)
		}
	})
	return s
}

// in returns the stack for use in a subtest, so failures are reported there.
func (s *stack) in(t *testing.T) *stack {
	c := *s
	c.t = t
	return &c
}

// setSource (re)writes main.tf with the given module source.
func (s *stack) setSource(source string) {
	s.t.Helper()
	require.NoError(s.t, os.WriteFile(filepath.Join(s.dir, "main.tf"), []byte(fmt.Sprintf(rootConfig, providerVersion, source)), 0o644))
}

func (s *stack) writeVars(vars map[string]any) {
	s.t.Helper()
	b, err := json.MarshalIndent(vars, "", "  ")
	require.NoError(s.t, err)
	require.NoError(s.t, os.WriteFile(filepath.Join(s.dir, "test.tfvars.json"), b, 0o600))
}

// apply applies vars and fails the test unless a following plan shows no changes.
func (s *stack) apply(vars map[string]any) {
	s.t.Helper()
	require.NoError(s.t, s.applyE(vars))
	s.requireNoChanges()
}

// applyE applies vars and returns the error, without the idempotency check.
func (s *stack) applyE(vars map[string]any) error {
	s.t.Helper()
	s.writeVars(vars)
	if err := s.init(); err != nil {
		return err
	}
	_, err := terraform.ApplyContextE(s.t, s.ctx, s.opts)
	return err
}

// init runs init; needed again after the module source changed.
func (s *stack) init() error {
	_, err := terraform.InitContextE(s.t, s.ctx, s.opts)
	return err
}

// requireDrift fails the test if a plan is empty, after a change behind its back.
func (s *stack) requireDrift(what string) {
	s.t.Helper()
	code, err := terraform.PlanExitCodeContextE(s.t, s.ctx, s.opts)
	require.NoError(s.t, err)
	require.Equal(s.t, 2, code, "plan must show the drift: %s", what)
}

// requireNoChanges fails the test, showing the plan, if a plan is not empty.
func (s *stack) requireNoChanges() {
	s.t.Helper()
	code, err := terraform.PlanExitCodeContextE(s.t, s.ctx, s.opts)
	require.NoError(s.t, err)
	if code != 0 {
		out, _ := terraform.PlanContextE(s.t, s.ctx, s.opts)
		s.t.Fatalf("plan after apply is not empty (exit code %d): the module is not idempotent\n%s", code, out)
	}
}

// ---------------------------------------------------------------------------
// Kubernetes
// ---------------------------------------------------------------------------

func kubectl(args ...string) (string, error) {
	cmd := exec.Command("kubectl", args...)
	cmd.Env = append(os.Environ(), "KUBECONFIG="+kubeconfig)
	out, err := cmd.CombinedOutput()
	if err != nil {
		return string(out), fmt.Errorf("kubectl %s: %w\n%s", strings.Join(args, " "), err, out)
	}
	return strings.TrimSpace(string(out)), nil
}

func mustKubectl(t *testing.T, args ...string) string {
	t.Helper()
	out, err := kubectl(args...)
	require.NoError(t, err)
	return out
}

// kubectlRetry runs kubectl, retrying a few times on errors (a busy API server),
// and fails the test if it keeps failing. Callers must never read a failed call
// as "not found": with --ignore-not-found, only an empty result means absent.
func kubectlRetry(t *testing.T, args ...string) string {
	t.Helper()
	var err error
	var out string
	for attempt := 0; attempt < 4; attempt++ {
		if out, err = kubectl(args...); err == nil {
			return out
		}
		time.Sleep(3 * time.Second)
	}
	t.Fatalf("kubectl keeps failing: %v", err)
	return ""
}

// get returns a jsonpath of an object, "" if the object is not found or the path
// is empty. A failing kubectl fails the test.
func get(t *testing.T, ns, kind, name, jsonpath string) string {
	t.Helper()
	return kubectlRetry(t, "-n", ns, "get", kind, name, "-o", "jsonpath="+jsonpath, "--ignore-not-found")
}

// exists reports whether an object exists. A failing kubectl fails the test.
func exists(t *testing.T, ns, kind, name string) bool {
	t.Helper()
	return kubectlRetry(t, "-n", ns, "get", kind, name, "-o", "name", "--ignore-not-found") != ""
}

func sanitize(s string) string {
	s = strings.ToLower(s)
	var b strings.Builder
	for _, r := range s {
		if (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') {
			b.WriteRune(r)
		} else {
			b.WriteRune('-')
		}
	}
	return strings.Trim(b.String(), "-")
}

// uniqueName returns prefix-xxxxx. Cluster names must be unique per run too: they
// are the object store folder, and Barman refuses to archive into a used folder.
func uniqueName(prefix string) string {
	return prefix + "-" + strings.ToLower(random.UniqueID())[:5]
}

// newNamespace creates a namespace that is deleted when the test ends, after the
// stacks (cleanups run in reverse order, so create it before the stacks).
func newNamespace(t *testing.T, prefix string) string {
	t.Helper()
	ns := uniqueName("t-" + prefix)
	mustKubectl(t, "create", "namespace", ns)
	t.Cleanup(func() {
		if t.Failed() {
			dumpNamespace(t, ns)
			if keepOnFail {
				t.Logf("KEEP_ON_FAILURE: namespace %s kept", ns)
				return
			}
		}
		_, _ = kubectl("delete", "namespace", ns, "--wait=false")
	})
	return ns
}

// dumpNamespace logs what is in a namespace, to debug a failed test.
func dumpNamespace(t *testing.T, ns string) {
	out, _ := kubectl("-n", ns, "get", "clusters.postgresql.cnpg.io,databases.postgresql.cnpg.io,backups.postgresql.cnpg.io,scheduledbackups.postgresql.cnpg.io,pods,pvc", "-o", "wide")
	t.Logf("--- namespace %s ---\n%s", ns, out)
	out, _ = kubectl("-n", ns, "get", "clusters.postgresql.cnpg.io", "-o", "jsonpath={range .items[*]}{.metadata.name}: {.status.phase} {.status.conditions}{\"\\n\"}{end}")
	t.Logf("--- cluster status ---\n%s", out)
	out, _ = kubectl("-n", ns, "get", "events", "--sort-by=.lastTimestamp")
	t.Logf("--- events ---\n%s", lastLines(out, 40))
}

func lastLines(s string, n int) string {
	lines := strings.Split(s, "\n")
	if len(lines) > n {
		lines = lines[len(lines)-n:]
	}
	return strings.Join(lines, "\n")
}

// eventually retries check until it returns true or the timeout expires.
func eventually(t *testing.T, timeout time.Duration, what string, check func() (bool, string)) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	var last string
	for {
		ok, msg := check()
		if ok {
			return
		}
		last = msg
		if time.Now().After(deadline) {
			t.Fatalf("timed out after %s waiting for %s; last state: %s", timeout, what, last)
		}
		time.Sleep(5 * time.Second)
	}
}

// ---------------------------------------------------------------------------
// CloudNativePG and PostgreSQL
// ---------------------------------------------------------------------------

const clusterKind = "clusters.postgresql.cnpg.io"

// waitHealthy waits until the cluster reports a healthy state with all instances ready.
func waitHealthy(t *testing.T, ns, name string, instances int) {
	t.Helper()
	eventually(t, 12*time.Minute, fmt.Sprintf("cluster %s/%s healthy with %d instances", ns, name, instances), func() (bool, string) {
		phase := get(t, ns, clusterKind, name, "{.status.phase}")
		ready := get(t, ns, clusterKind, name, "{.status.readyInstances}")
		return phase == "Cluster in healthy state" && ready == fmt.Sprint(instances),
			fmt.Sprintf("phase=%q readyInstances=%q", phase, ready)
	})
}

func primaryPod(t *testing.T, ns, cluster string) string {
	t.Helper()
	pod := get(t, ns, clusterKind, cluster, "{.status.currentPrimary}")
	require.NotEmpty(t, pod, "cluster %s/%s has no current primary", ns, cluster)
	return pod
}

// psql runs SQL as the postgres superuser on the primary, over the local socket.
func psql(t *testing.T, ns, cluster, db, sql string) (string, error) {
	t.Helper()
	return kubectl("-n", ns, "exec", primaryPod(t, ns, cluster), "-c", "postgres", "--",
		"psql", "-U", "postgres", "-d", db, "-XtAq", "-v", "ON_ERROR_STOP=1", "-c", sql)
}

func mustPsql(t *testing.T, ns, cluster, db, sql string) string {
	t.Helper()
	out, err := psql(t, ns, cluster, db, sql)
	require.NoError(t, err)
	return out
}

// psqlLogin connects as user/password over TCP (scram), like an application would.
func psqlLogin(t *testing.T, ns, cluster, user, password, db string) error {
	t.Helper()
	_, err := kubectl("-n", ns, "exec", primaryPod(t, ns, cluster), "-c", "postgres", "--",
		"env", "PGPASSWORD="+password, "PGCONNECT_TIMEOUT=5",
		"psql", "-h", "localhost", "-U", user, "-d", db, "-XtAq", "-c", "select 1")
	return err
}

// eventuallyLogin waits until user can log in: managed role passwords are
// reconciled asynchronously.
func eventuallyLogin(t *testing.T, ns, cluster, user, password, db string) {
	t.Helper()
	eventually(t, 3*time.Minute, fmt.Sprintf("login as %s to %s", user, db), func() (bool, string) {
		err := psqlLogin(t, ns, cluster, user, password, db)
		if err != nil {
			return false, err.Error()
		}
		return true, ""
	})
}

// eventuallySQL waits until a query on the primary returns want.
func eventuallySQL(t *testing.T, ns, cluster, db, sql, want string) {
	t.Helper()
	eventually(t, 5*time.Minute, fmt.Sprintf("%q = %q on %s/%s", sql, want, ns, cluster), func() (bool, string) {
		out, err := psql(t, ns, cluster, db, sql)
		if err != nil {
			return false, err.Error()
		}
		return out == want, out
	})
}

func waitDatabaseApplied(t *testing.T, ns, name string) {
	t.Helper()
	eventually(t, 5*time.Minute, "Database "+name+" applied", func() (bool, string) {
		applied := get(t, ns, "databases.postgresql.cnpg.io", name, "{.status.applied}")
		return applied == "true", fmt.Sprintf("applied=%q message=%q", applied, get(t, ns, "databases.postgresql.cnpg.io", name, "{.status.message}"))
	})
}

// runPod runs a command in a one-off pod and returns its output. Not `kubectl run
// -i --rm`: that loses the output when the pod ends before kubectl attaches.
func runPod(t *testing.T, ns, image string, command ...string) string {
	t.Helper()
	pod := uniqueName("client")
	args := append([]string{"-n", ns, "run", pod, "--restart=Never", "--image=" + image, "--command", "--"}, command...)
	mustKubectl(t, args...)
	defer func() { _, _ = kubectl("-n", ns, "delete", "pod", pod, "--wait=false") }()
	eventually(t, 3*time.Minute, "pod "+pod+" finished", func() (bool, string) {
		phase := get(t, ns, "pod", pod, "{.status.phase}")
		return phase == "Succeeded" || phase == "Failed", "phase=" + phase
	})
	out := mustKubectl(t, "-n", ns, "logs", pod)
	require.Equal(t, "Succeeded", get(t, ns, "pod", pod, "{.status.phase}"), "pod %s failed:\n%s", pod, out)
	return out
}

// secretValue returns a decoded key of a Secret.
func secretValue(t *testing.T, ns, name, key string) string {
	t.Helper()
	out := mustKubectl(t, "-n", ns, "get", "secret", name, "-o", "go-template={{index .data \""+key+"\" | base64decode}}")
	return out
}

// switchWAL closes the current WAL segment and waits until the archiver has
// shipped it, so the archive covers everything written before the call.
func switchWAL(t *testing.T, ns, cluster string) {
	t.Helper()
	// pg_switch_wal does nothing on an unused segment: write a record first.
	mustPsql(t, ns, cluster, "postgres", "select pg_create_restore_point('switch-wal')")
	wal := mustPsql(t, ns, cluster, "postgres", "select pg_walfile_name(pg_switch_wal())")
	eventually(t, 5*time.Minute, "WAL "+wal+" archived", func() (bool, string) {
		// last_archived_wal alone: NULL (nothing archived yet) comes back as "".
		last, err := psql(t, ns, cluster, "postgres", "select coalesce(last_archived_wal, '') from pg_stat_archiver")
		if err != nil {
			return false, err.Error()
		}
		failed, _ := psql(t, ns, cluster, "postgres", "select failed_count || ' ' || coalesce(last_failed_wal, '-') from pg_stat_archiver")
		return last != "" && last >= wal, fmt.Sprintf("last_archived_wal=%q failed_count/last_failed_wal=%q", last, failed)
	})
}

// waitPluginSidecar waits for the rollout that adds the Barman plugin's sidecar.
func waitPluginSidecar(t *testing.T, ns, cluster string) {
	t.Helper()
	eventually(t, 10*time.Minute, "plugin sidecar on the primary", func() (bool, string) {
		c := get(t, ns, "pod", primaryPod(t, ns, cluster), "{.spec.initContainers[*].name} {.spec.containers[*].name}")
		return strings.Contains(c, "plugin-barman-cloud"), "containers=" + c
	})
}

// backup creates an on-demand Backup and waits for it to complete.
func backup(t *testing.T, ns, cluster, method string) string {
	t.Helper()
	name := uniqueName(cluster + "-od")
	spec := fmt.Sprintf(`{"apiVersion":"postgresql.cnpg.io/v1","kind":"Backup","metadata":{"name":%q,"namespace":%q},"spec":{"cluster":{"name":%q},"method":%q%s}}`,
		name, ns, cluster, method, map[bool]string{true: `,"pluginConfiguration":{"name":"barman-cloud.cloudnative-pg.io"}`, false: ""}[method == "plugin"])
	f := filepath.Join(t.TempDir(), "backup.json")
	require.NoError(t, os.WriteFile(f, []byte(spec), 0o644))
	mustKubectl(t, "apply", "-f", f)
	waitBackupCompleted(t, ns, name)
	return name
}

func waitBackupCompleted(t *testing.T, ns, name string) {
	t.Helper()
	eventually(t, 10*time.Minute, "Backup "+name+" completed", func() (bool, string) {
		phase := get(t, ns, "backups.postgresql.cnpg.io", name, "{.status.phase}")
		if phase == "failed" {
			t.Fatalf("backup %s failed: %s", name, get(t, ns, "backups.postgresql.cnpg.io", name, "{.status.error}"))
		}
		return phase == "completed", "phase=" + phase
	})
}

// ---------------------------------------------------------------------------
// Inputs
// ---------------------------------------------------------------------------

// baseCluster is a small cluster that fits several at once on kind.
func baseCluster(name, ns string, extra map[string]any) map[string]any {
	c := map[string]any{
		"name":          name,
		"namespace":     ns,
		"instances":     1,
		"storage_class": "standard",
		"storage_size":  "1Gi",
		"resources": map[string]any{
			"requests": map[string]any{"memory": "256Mi", "cpu": "50m"},
		},
		"postgresql_shared_buffers":       "64MB",
		"postgresql_effective_cache_size": "256MB",
	}
	for k, v := range extra {
		c[k] = v
	}
	return c
}

func s3Backup(method string, extra map[string]any) map[string]any {
	b := map[string]any{
		"enabled":              true,
		"method":               method,
		"s3_endpoint_url":      s3Endpoint,
		"s3_bucket_name":       s3Bucket,
		"s3_access_key_id":     s3AccessKey,
		"s3_secret_access_key": s3SecretKey,
		"wal_compression":      "gzip",
		"schedule":             "0 0 0 * * *",
	}
	for k, v := range extra {
		b[k] = v
	}
	return b
}

func db(name, owner, password string, extra map[string]any) map[string]any {
	d := map[string]any{"name": name, "owner": owner, "password": password}
	for k, v := range extra {
		d[k] = v
	}
	return d
}
