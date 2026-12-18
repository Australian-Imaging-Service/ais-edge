#!/usr/bin/env bash
# The pipeline tool is accessionflow (called xnat-ingest before 0.18.0).
# =============================================================================
# The values matrix — the single definition of every case CI renders.
# =============================================================================
# Sourced by scripts/ci/render.sh and scripts/ci/negative.sh. Running it
# directly just writes the values files and lists the cases, which is useful
# for reproducing one case by hand:
#
#   scripts/ci/values.sh
#   helm template mgmt charts/mgmt -f $CI_VALUES_DIR/mgmt-base.yaml \
#                                  -f $CI_VALUES_DIR/mgmt-two-edges.yaml
#
# WHY THE VALUES LIVE HERE AND NOT IN charts/*/ci-values.yaml
# A values file next to the chart looks like a supported configuration and
# gets copied into a site. These are test fixtures; they belong to the test.
#
# NOTHING IN HERE IS A CREDENTIAL. Every case references Secrets by name only,
# exactly as the charts require. If a future case appears to need a password,
# the chart has a bug, not the fixture.
# =============================================================================
set -euo pipefail

# shellcheck source=scripts/ci/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

V="$CI_VALUES_DIR"
mkdir -p "$V"

# =============================================================================
# Base values — the minimum each chart needs to render at all.
# =============================================================================
# These are NOT "chart defaults": both charts deliberately refuse to render
# with several keys unset (domain, clusterLabel, the S3 bucket, the deid
# policy acknowledgement), because a default for any of them would be a wrong
# answer that installs cleanly. The base file supplies exactly those, and
# nothing else, so `<chart>-defaults` really is the shipped configuration plus
# the operator's mandatory answers.

cat >"$V/mgmt-base.yaml" <<'EOF'
domain:
  internal: ci.198-51-100-10.nip.io
  mgmtNodeIP: "198.51.100.10"
observability:
  alerting:
    emailFrom: ais-edge-ci@example.invalid
    emailTo: ops@example.invalid
    smtpHost: smtp.example.invalid
edges:
  # exposure: nodePort with EXPLICIT ports, which is what the chart requires —
  # the ports are deliberately not derived from list position.
  - name: edge-alpha
    nodeIP: 198.51.100.21
    s3SecretRef: edge-alpha-s3
    exposure: nodePort
    apiNodePort: 30443
    konnectivityNodePort: 30132
EOF

cat >"$V/edge-base.yaml" <<'EOF'
clusterLabel: edge-alpha
hostAliases:
  enabled: true
  mgmtNodeIP: "198.51.100.10"
  hostnames: ["seaweedfs.ci.198-51-100-10.nip.io", "loki.ci.198-51-100-10.nip.io"]
upload:
  mode: direct
deid:
  engine: orthanc
  policyReviewed: true
orthanc:
  deid:
    aetMap:
      SIEMENS_3T: {project: CI_RESEARCH}
    profile:
      DeidMode: "Basic"
      Force: true
      RemovePrivateTags: true
      Keep: ["StudyInstanceUID", "SeriesInstanceUID"]
      Replace:
        PatientName: "ANON"
        # The assign stage reads project/subject/session from these three and
        # has no other source, so a profile without them is not a valid site —
        # it renders, de-identifies, and then stalls every session at assign.
        # This base is the VALID baseline every negative case builds on: leave
        # them out and each of those cases fails on this instead of on the one
        # thing it is meant to be testing.
        ClinicalTrialProtocolID: "${ProjectCode}"
        ClinicalTrialSubjectID: "${SubjectHash}"
        ClinicalTrialTimePointID: "${SessionHash}"
EOF

# =============================================================================
# POSITIVE overlays — combinations that must RENDER.

cat >"$V/edge-backup-off.yaml" <<'EOF'
deid: {engine: none, policyReviewed: true}
storage:
  facilityBackup: {enabled: false}
dataPolicy: {enabled: true}
EOF
cat >"$V/edge-backup-policy-off.yaml" <<'EOF'
dataPolicy:
  enabled: true
  originals:
    facilityBackup: {enabled: false}
EOF
# =============================================================================

# -- mgmt ---------------------------------------------------------------------

# A second site. Every per-edge object (Cluster, S3 identity, bucket, uploader
# Deployment, reclaimer CronJob, Ingress host) is ranged from this list, so one
# entry never exercises the naming that two entries collide on.
cat >"$V/mgmt-two-edges.yaml" <<'EOF'
edges:
  - name: edge-alpha
    nodeIP: 198.51.100.21
    s3SecretRef: edge-alpha-s3
    exposure: nodePort
    apiNodePort: 30443
    konnectivityNodePort: 30132
  - name: edge-beta
    nodeIP: 198.51.100.22
    s3SecretRef: edge-beta-s3
    exposure: nodePort
    apiNodePort: 30444
    konnectivityNodePort: 30133
EOF

# The other exposure mode: ClusterIP behind the ssl-passthrough Ingress, no
# cluster-wide port to track. Both modes have to render, because the chart
# supports a fleet with one site on each during a migration.
cat >"$V/mgmt-sni-exposure.yaml" <<'EOF'
edges:
  - name: edge-alpha
    nodeIP: 198.51.100.21
    s3SecretRef: edge-alpha-s3
    exposure: sni
  - name: edge-beta
    nodeIP: 198.51.100.22
    s3SecretRef: edge-beta-s3
    exposure: nodePort
    apiNodePort: 30444
    konnectivityNodePort: 30133
EOF

cat >"$V/mgmt-observability-off.yaml" <<'EOF'
observability:
  enabled: false
EOF

# dataPolicy on and dryRun off: the reclaimer's real code path.
cat >"$V/mgmt-datapolicy-on.yaml" <<'EOF'
dataPolicy:
  enabled: true
  dryRun: false
EOF

# A management node with no SeaweedFS: Loki on a filesystem PVC, no uploader,
# no reclaimer. This is the tier-1 shape, and it is the case where the
# loki.storage / seaweedfs.enabled coupling has to hold.
cat >"$V/mgmt-no-seaweedfs.yaml" <<'EOF'
seaweedfs:
  enabled: false
xnatUpload:
  enabled: false
observability:
  loki:
    storage: filesystem
dataPolicy:
  derived:
    s3Staged:
      reclaim: never
EOF

# The shared-bucket layout, kept only so sites can migrate one at a time.
cat >"$V/mgmt-shared-bucket.yaml" <<'EOF'
seaweedfs:
  perSiteBuckets: false
EOF

# Let's Encrypt staging with a DNS-01 solver. Exercises the ACME ClusterIssuer
# branch, which is otherwise never rendered.
cat >"$V/mgmt-letsencrypt.yaml" <<'EOF'
certManager:
  issuer: letsencrypt-staging
  acme:
    email: ci@example.invalid
    server: https://acme-staging-v02.api.letsencrypt.org/directory
    dns01Solver:
      route53:
        region: ap-southeast-2
        accessKeyIDSecretRef: {name: route53-credentials, key: access-key-id}
        secretAccessKeySecretRef: {name: route53-credentials, key: secret-access-key}
EOF

# -- edge ---------------------------------------------------------------------

# Tier-1: no management plane, no S3, no CA plumbing.
cat >"$V/edge-upload-direct.yaml" <<'EOF'
upload:
  mode: direct
observability:
  enabled: false
EOF

# A site that turns the manifest check off still gets --dont-require-manifest.
cat >"$V/edge-upload-direct-no-manifest.yaml" <<'EOF'
upload:
  direct:
    requireManifest: false
EOF

# The reclaimer slowed to every 6h, alertAfter raised with it (floor 12h50m).
# It must render, and promtool.sh checks its threshold is 13h in seconds, so a
# template that hardcoded the default would be caught.
# A NUMERIC interval (Helm reads it as float64): the reporter's INTERVAL env
# must be "3600", and DataPolicyReporterSilent's window 3 x 3600 = 10800s.
printf 'dataPolicy:\n  reporter:\n    interval: 3600\n' >"$V/edge-reporter-interval-3600.yaml"
cat >"$V/edge-reclaimer-six-hourly.yaml" <<'EOF'
dataPolicy:
  derived:
    stagedReclaimer:
      schedule: "17 */6 * * *"
      alertAfter: 13h
EOF

cat >"$V/edge-obsstack-on.yaml" <<'EOF'
# Alerting is required whenever the local stack is on: without it Alertmanager
# renders with receiver "null" and every alert is discarded. The guard refuses
# that, so a POSITIVE fixture exercising the stack has to supply it.
observability:
  enabled: true
  stack:
    enabled: true
    alerting:
      emailTo: imaging-ops@example.org
      smtpHost: smtp.example.org
  loki:
    clientCertSecret: ''
    caBundleSecret: ''
EOF

# The reporter switched off, with the stack on. DataPolicyReporterSilent must
# not render here: with no reporter it would fire for ever. runtime-templates.sh
# checks the rule and the reporter DaemonSet come and go together.
cat >"$V/edge-reporter-off.yaml" <<'EOF'
dataPolicy:
  reporter:
    enabled: false
EOF

cat >"$V/edge-observability-on.yaml" <<'EOF'
observability:
  enabled: true
  loki:
    endpoint: "https://loki.ci.198-51-100-10.nip.io"
    clientCertSecret: loki-push-client-tls
    caBundleSecret: ca-bundle
EOF

cat >"$V/edge-samba-on.yaml" <<'EOF'
samba:
  enabled: true
  existingSecret: samba-credentials
EOF

# fileDrop with reclaim left at 'never' — the only combination the chart
# permits, and the point of the guard the negative case below covers.
cat >"$V/edge-filedrop-on.yaml" <<'EOF'
ingest:
  fileDrop:
    enabled: true
EOF

cat >"$V/edge-datapolicy-on.yaml" <<'EOF'
dataPolicy:
  enabled: true
  dryRun: false
EOF

# LEADING ZEROS ARE DECIMAL. edge.durationSeconds used int64, which reads a
# leading zero as octal: "08d" rendered 0 ("expire immediately"), "010d" 8 days.
# runtime-templates.sh checks each row's seconds column.
# QUOTED on purpose: YAML reads an unquoted 07200 as octal itself.
# 9999999999s is the 10-digit ceiling; one digit more is a negative case.
cat >"$V/edge-duration-base10.yaml" <<'EOF'
dataPolicy:
  originals:
    facilityBackup:
      retain: "9999999999s"
    quarantine:
      alertAfter: "07200"
  derived:
    orthancStorage:
      minAge: "010d"
    assigned:
      minAge: "08d"
EOF

# WHITESPACE AROUND A DURATION. The parser (edge.durationSeconds) trims a value
# before it reads it, so retain: " 1h " is accepted and gives 3600. The stage
# table must hand the engine the SAME trimmed word next to those seconds, or
# the engine's own word check sees a non-duration and keeps the original for
# ever. Helm's trim strips Unicode blanks too, which a shell loop does not:
# U+00A0 (no-break space) and U+2003 (em space) are the cases here.
# runtime-templates.sh asserts the word and the seconds of both rows.
cat >"$V/edge-duration-padded.yaml" <<'EOF'
dataPolicy:
  originals:
    facilityBackup:
      retain: "\u00a01h\u00a0"
    quarantine:
      retain: "\u20031h\u2003"
EOF

# De-identification off. One key now, and the group label needs no clearing:
# the chart derives it from the engine, so it cannot be left dangling.
# policyReviewed is what acknowledges that identifiable data would reach XNAT.
cat >"$V/edge-deid-off.yaml" <<'EOF'
deid:
  engine: none
  policyReviewed: true
EOF

# THE SHIPPED ENGINE, RENDERED. deid.engine defaults to ingest, but edge-base
# pins orthanc, so without this no positive case renders the ingest layout
# (uploader and policy engine on /data/deidentified, assign still on
# /data/assigned) and the wiring check in runtime-templates.sh has nothing to
# compare. edge-direct-ingest-reclaim also renders the staged-reclaimer CronJob
# that owns the terminal tree under direct upload; neg-edge-reclaim-deid-onuploaded
# keeps the same declaration failing under Orthanc-deid, where nothing owns it.
# ingest.package is turned OFF here so this stays the deidentified-is-terminal
# layout; edge-deid-ingest-package below is the same with the package stage on.
cat >"$V/edge-deid-ingest.yaml" <<'EOF'
deid:
  engine: ingest
dataPolicy:
  derived:
    assigned:
      reclaim: onDeidentified
    deidentified:
      reclaim: onUploaded
ingest:
  assign:
    tagMapping: {project: StudyID, subject: PSEUDONYM_TAG, session: PSEUDONYM_SESSION_TAG}
  deidentify:
    specs:
      "__default__/medimage/dicom-series": |
        FORMAT dicom
  package:
    enabled: false
EOF

# THE RE-IDENTIFICATION MAP KEY. deidentify must get it as
# ACFLOW_REID_ENCRYPT_KEY (accessionflow 0.18.0 and later), read from the
# Secret key XINGEST_REID_ENCRYPT_KEY, so a site's existing Secret keeps
# working. A wrong variable name is SILENT: the maps are then written in plain
# text. cli-contract checks the name; runtime-templates checks the Secret key.
cat >"$V/edge-reid-key.yaml" <<'EOF'
ingest:
  deidentify:
    reidEncryptKeySecret: reid-key
EOF

# THE PACKAGE STAGE ON, as it is by default under deid.engine=ingest. The
# uploader, the policy engine and the staged-reclaimer move to /data/packaged,
# and /data/deidentified becomes an intermediate tree the package stage
# retires (onPackaged). Layered on edge-deid-ingest.yaml.
cat >"$V/edge-deid-ingest-package.yaml" <<'EOF'
dataPolicy:
  derived:
    deidentified:
      reclaim: auto
    packaged:
      reclaim: onUploaded
ingest:
  package:
    enabled: true
  extraPipPackages:
    - "git+https://github.com/Australian-Imaging-Service/fileformats-vendor-australianimagingservice.git@v0.1.2"
    - "git+https://github.com/Australian-Imaging-Service/fileformats-vendor-australianimagingservice.git@v0.1.2#subdirectory=extras"
EOF

# ANNOTATE ON. Layered after edge-base/edge-upload-direct/edge-datapolicy-on, with or
# without edge-deid-ingest.yaml. assigned and annotated reclaim are reset to auto so
# the stage chooses its own words (onAnnotated / onDeidentified / onUploaded).
cat >"$V/edge-annotate.yaml" <<'EOF'
dataPolicy:
  derived:
    assigned:
      reclaim: auto
    annotated:
      reclaim: auto
ingest:
  annotate:
    enabled: true
    extract:
      ci_test_field: CI_TEST_SPECIFIER
EOF

cat >"$V/edge-cloud.yaml" <<'EOF'
topology: cloud
hostAliases:
  enabled: false
EOF

# Slack configured. The ONLY case that renders the Slack half of the
# Alertmanager config: slackWebhookSecretRef switches the severity=info and
# severity=critical routes onto the Slack receivers AND splices
# files/alertmanager-slack-receivers.yaml in. Without a case here that branch
# ships untested — which is how every info alert came to be routed at a
# webhook file no Secret ever provided.
#
# alertmanagerSpec.secrets has to be restated in full: the guard in
# templates/observability.yaml requires the webhook Secret to be mounted, and
# Helm REPLACES lists rather than merging them, so naming only the new one
# would drop alertmanager-smtp and trip the SMTP guard first.
cat >"$V/mgmt-slack.yaml" <<'EOF'
observability:
  alerting:
    slackWebhookSecretRef: alertmanager-slack
kube-prometheus-stack:
  alertmanager:
    alertmanagerSpec:
      secrets:
        - alertmanager-smtp
        - alertmanager-slack
EOF

# =============================================================================
# NEGATIVE overlays — each one injects exactly ONE defect.
# =============================================================================
# Each is applied on top of a base that is already in the positive matrix, so
# the only thing that can make the render fail is the injected defect. The
# expected-substring in the case table is what turns "it failed" into "it
# failed for the reason we claim", which is the difference between a test and
# a coincidence.
#
# `key: null` rather than `key: {}` where a map has to be CLEARED: Helm
# coalesces maps, so an empty map in an overlay leaves the base value intact
# and the case would silently pass for the wrong reason.

# -- mgmt ---------------------------------------------------------------------
printf 'domain:\n  internal: ""\n'                        >"$V/neg-mgmt-no-domain.yaml"
printf 'domain:\n  mgmtNodeIP: ""\n'                      >"$V/neg-mgmt-no-nodeip.yaml"

cat >"$V/neg-mgmt-duplicate-edges.yaml" <<'EOF'
edges:
  - name: edge-alpha
    s3SecretRef: edge-alpha-s3
    exposure: sni
  - name: edge-alpha
    s3SecretRef: edge-alpha-s3
    exposure: sni
EOF

cat >"$V/neg-mgmt-edge-no-name.yaml" <<'EOF'
edges:
  - nodeIP: 198.51.100.21
    s3SecretRef: edge-alpha-s3
    exposure: sni
EOF

cat >"$V/neg-mgmt-edge-no-s3secret.yaml" <<'EOF'
edges:
  - name: edge-alpha
    nodeIP: 198.51.100.21
    exposure: sni
EOF

# An edge name that is not a DNS-1123 label. The `.` is the point: the name is
# interpolated into the auth-tls-match-cn regex on the Loki push Ingress, where
# a metacharacter WIDENS what is accepted instead of erroring.
cat >"$V/neg-mgmt-edge-name-not-label.yaml" <<'EOF'
edges:
  - name: edge.alpha
    nodeIP: 198.51.100.21
    s3SecretRef: edge-alpha-s3
    exposure: sni
EOF

# ---- k0smotron exposure ------------------------------------------------------
# The bug these guard against: a NodePort derived from an edge's POSITION in
# the list moves to another site's number when the list is reordered, while
# helm.sh/resource-policy: keep leaves the old Service holding the old one.
cat >"$V/neg-mgmt-edge-no-nodeport.yaml" <<'EOF'
edges:
  - name: edge-alpha
    s3SecretRef: edge-alpha-s3
    exposure: nodePort
EOF

cat >"$V/neg-mgmt-nodeport-out-of-range.yaml" <<'EOF'
edges:
  - name: edge-alpha
    s3SecretRef: edge-alpha-s3
    exposure: nodePort
    apiNodePort: 8443
    konnectivityNodePort: 30132
EOF

cat >"$V/neg-mgmt-nodeport-collision.yaml" <<'EOF'
edges:
  - name: edge-alpha
    s3SecretRef: edge-alpha-s3
    exposure: nodePort
    apiNodePort: 30443
    konnectivityNodePort: 30132
  - name: edge-beta
    s3SecretRef: edge-beta-s3
    exposure: nodePort
    apiNodePort: 30443
    konnectivityNodePort: 30133
EOF

cat >"$V/neg-mgmt-bad-exposure.yaml" <<'EOF'
edges:
  - name: edge-alpha
    s3SecretRef: edge-alpha-s3
    exposure: loadBalancer
EOF

cat >"$V/neg-mgmt-sni-with-nodeport.yaml" <<'EOF'
edges:
  - name: edge-alpha
    s3SecretRef: edge-alpha-s3
    exposure: sni
    apiNodePort: 30443
EOF

# Two sites claiming one hostname: nginx routes by SNI, so one site's workers
# would reach the other site's control plane.
cat >"$V/neg-mgmt-duplicate-hostname.yaml" <<'EOF'
edges:
  - name: edge-alpha
    s3SecretRef: edge-alpha-s3
    exposure: sni
    apiHost: k0s.ci.198-51-100-10.nip.io
  - name: edge-beta
    s3SecretRef: edge-beta-s3
    exposure: sni
    apiHost: k0s.ci.198-51-100-10.nip.io
EOF

# The fleet-wide hostnames that produced the collision in the first place.
cat >"$V/neg-mgmt-fleetwide-hostnames.yaml" <<'EOF'
hostnames:
  k0sApi: k0s.ci.198-51-100-10.nip.io
EOF

# The vector subchart's customConfig is not templated by Helm, so the Loki
# address in it is a literal nothing keeps in step with the release. Both
# halves of the drift are covered: the namespace it names, and the Service.
cat >"$V/neg-mgmt-vector-loki-wrong-ns.yaml" <<'EOF'
vector:
  customConfig:
    sinks:
      loki:
        endpoint: http://mgmt-loki.observability.svc.cluster.local:3100
EOF

cat >"$V/neg-mgmt-vector-loki-wrong-svc.yaml" <<'EOF'
vector:
  customConfig:
    sinks:
      loki:
        endpoint: http://loki:3100
EOF

cat >"$V/neg-mgmt-loki-s3-no-seaweedfs.yaml" <<'EOF'
seaweedfs:
  enabled: false
observability:
  loki:
    storage: s3
EOF

printf 'observability:\n  alerting:\n    emailTo: ""\n'   >"$V/neg-mgmt-no-emailto.yaml"
printf 'observability:\n  alerting:\n    smtpHost: ""\n'  >"$V/neg-mgmt-no-smtphost.yaml"
printf 'xnatUpload:\n  xnatSecretRef: ""\n'               >"$V/neg-mgmt-no-xnatsecret.yaml"
printf 'k0smotron:\n  persistence:\n    type: emptyDir\n' >"$V/neg-mgmt-k0smotron-emptydir.yaml"

cat >"$V/neg-mgmt-le-no-email.yaml" <<'EOF'
certManager:
  issuer: letsencrypt-prod
  acme:
    email: ""
    dns01Solver:
      route53: {region: ap-southeast-2}
EOF

cat >"$V/neg-mgmt-le-no-dns01.yaml" <<'EOF'
certManager:
  issuer: letsencrypt-prod
  acme:
    email: ci@example.invalid
    dns01Solver: null
EOF

# Staging issuer still pointed at the production ACME directory: the case
# where "I am testing" spends the real rate limit.
cat >"$V/neg-mgmt-le-staging-prod-url.yaml" <<'EOF'
certManager:
  issuer: letsencrypt-staging
  acme:
    email: ci@example.invalid
    server: https://acme-v02.api.letsencrypt.org/directory
    dns01Solver:
      route53: {region: ap-southeast-2}
EOF

printf 'certManager:\n  ca:\n    commonName: "Some Other CA"\n' >"$V/neg-mgmt-ca-commonname.yaml"
printf 'certManager:\n  ca:\n    mode: bogus\n'                 >"$V/neg-mgmt-ca-bad-mode.yaml"
printf 'certManager:\n  clusterResourceNamespace: ""\n'         >"$V/neg-mgmt-no-cm-namespace.yaml"

cat >"$V/neg-mgmt-ca-intermediate-no-secret.yaml" <<'EOF'
certManager:
  ca:
    mode: intermediate
    intermediate:
      secretRef: ""
EOF

printf 'ingressNginx:\n  sslPassthrough: false\n'         >"$V/neg-mgmt-no-sslpassthrough.yaml"

cat >"$V/neg-mgmt-reclaimer-no-uploader.yaml" <<'EOF'
xnatUpload:
  enabled: false
EOF

cat >"$V/neg-mgmt-reclaimer-no-seaweedfs.yaml" <<'EOF'
seaweedfs:
  enabled: false
observability:
  loki:
    storage: filesystem
EOF

# The subchart-coupling guards. Each of these is a value that looks harmless
# on its own and silently disconnects a whole subsystem.
cat >"$V/neg-mgmt-am-configsecret.yaml" <<'EOF'
kube-prometheus-stack:
  alertmanager:
    alertmanagerSpec:
      configSecret: some-other-secret
EOF

cat >"$V/neg-mgmt-am-smtp-not-mounted.yaml" <<'EOF'
kube-prometheus-stack:
  alertmanager:
    alertmanagerSpec:
      secrets: null
EOF

cat >"$V/neg-mgmt-grafana-secret-mismatch.yaml" <<'EOF'
kube-prometheus-stack:
  grafana:
    admin:
      existingSecret: not-the-one-the-chart-creates
EOF

cat >"$V/neg-mgmt-loki-ruler-not-mounted.yaml" <<'EOF'
loki:
  singleBinary:
    extraVolumes: null
EOF

# The landmine from the imperative installer: a rule selector hardcoded to a
# release name that is no longer ours.
cat >"$V/neg-mgmt-prom-release-label.yaml" <<'EOF'
observability:
  prometheusReleaseLabel: kube-prometheus-stack
EOF

# ---- cert-sync ---------------------------------------------------------------
# cert-sync is the job that stops an edge from silently holding an expired
# certificate after cert-manager renews it on the management side. Its guards
# are therefore guards on the thing that makes the renewal visible at all, and
# two of them (the CA namespace and the tls.key refusal) are the difference
# between "syncs nothing forever" and "distributes the fleet CA private key".


# POSITIVE counterpart: Clusters managed outside the chart is a supported and
# correct configuration, and it is the one stream-2-ab-dev actually runs.
printf 'k0smotron:\n  enabled: false\n'                   >"$V/mgmt-k0smotron-external.yaml"
printf 'certSync:\n  secrets: null\n'                     >"$V/neg-mgmt-certsync-no-secrets.yaml"
printf 'certSync:\n  schedule: "@daily"\n'                >"$V/neg-mgmt-certsync-schedule-macro.yaml"
printf 'certSync:\n  schedule: "23 3 * * 1"\n'            >"$V/neg-mgmt-certsync-schedule-weekly.yaml"

# An entry with no destination.namespace. There is deliberately no default, so
# this must be an error rather than a Secret written where nothing reads it.
cat >"$V/neg-mgmt-certsync-no-destination.yaml" <<'EOF'
certSync:
  secrets:
    - source:
        namespace: cert-manager
        name: ais-edge-ca-secret
        keys: {ca.crt: ca.crt}
      destination:
        name: ca-bundle
EOF

# No `keys` map: the whole-Secret copy that would put the fleet CA private key
# on every edge.
cat >"$V/neg-mgmt-certsync-no-keys.yaml" <<'EOF'
certSync:
  secrets:
    - source:
        namespace: cert-manager
        name: ais-edge-ca-secret
      destination: {namespace: logging, name: ca-bundle}
EOF

# The CA Secret sourced from the wrong namespace. cert-manager writes it into
# its --cluster-resource-namespace; one namespace away it exists and never
# syncs, and every run logs sync_failed rather than erroring.
# The certSync entry that delivers the edge S3 credential names its source as
# "<edge>-s3", but cert-sync substitutes <edge> and nothing else — so an edge
# whose s3SecretRef points somewhere else would have the credential synced from
# a Secret that does not exist. sync_failed every six hours, the edge never
# receives s3-edge-credentials, and its uploader sits in
# CreateContainerConfigError; none of the three symptoms names the cause.
cat >"$V/neg-mgmt-certsync-s3-name-mismatch.yaml" <<'EOF'
edges:
  - name: edge-alpha
    nodeIP: "10.0.0.2"
    s3SecretRef: some-other-name
    uploadSecretRef: seaweedfs-upload
    exposure: sni
certSync:
  secrets:
    - source:
        namespace: cert-manager
        name: ais-edge-ca-secret
        keys: {ca.crt: ca.crt}
      destination: {namespace: xnat-ingest, name: ca-bundle, type: Opaque}
    - source:
        namespace: ais-mgmt
        name: "<edge>-s3"
        keys: {access-key: access-key, secret-key: secret-key}
      destination: {namespace: xnat-ingest, name: s3-edge-credentials, type: Opaque}
EOF

cat >"$V/neg-mgmt-certsync-ca-wrong-ns.yaml" <<'EOF'
certSync:
  secrets:
    - source:
        namespace: ais-mgmt
        name: ais-edge-ca-secret
        keys: {ca.crt: ca.crt}
      destination: {namespace: logging, name: ca-bundle}
EOF

# Copying tls.key out of the CA Secret: every edge could then mint a
# certificate for any hostname in the fleet.
cat >"$V/neg-mgmt-certsync-tls-key.yaml" <<'EOF'
certSync:
  secrets:
    - source:
        namespace: cert-manager
        name: ais-edge-ca-secret
        keys:
          ca.crt: ca.crt
          tls.key: tls.key
      destination: {namespace: logging, name: ca-bundle}
EOF

# mTLS on the push path with no distribution mechanism at all: cert-manager
# issues every client certificate on the management cluster and nothing carries
# any of them to a site.
printf 'certSync:\n  enabled: false\n'                    >"$V/neg-mgmt-loki-mtls-no-certsync.yaml"

# certSync is on and well-formed, but carries only the CA bundle. The push
# Ingress still demands a client certificate, so every edge fails the handshake
# — and the alerts that would report it are built from the logs that stop.
cat >"$V/neg-mgmt-loki-mtls-no-client-cert.yaml" <<'EOF'
certSync:
  secrets:
    - source:
        namespace: cert-manager
        name: ais-edge-ca-secret
        keys: {ca.crt: ca.crt}
      destination: {namespace: logging, name: ca-bundle, type: Opaque}
EOF

# | , = are the delimiters of the spec file cert-sync.sh parses, so a name
# containing one is read as a different instruction rather than rejected.
cat >"$V/neg-mgmt-certsync-delimiter-in-name.yaml" <<'EOF'
certSync:
  secrets:
    - source:
        namespace: cert-manager
        name: ais-edge-ca-secret
        keys: {ca.crt: ca.crt}
      destination: {namespace: logging, name: "ca-bundle,extra"}
EOF

cat >"$V/neg-mgmt-certsync-delimiter-in-key.yaml" <<'EOF'
certSync:
  secrets:
    - source:
        namespace: cert-manager
        name: ais-edge-ca-secret
        keys: {ca.crt: "ca.crt=x"}
      destination: {namespace: logging, name: ca-bundle}
EOF

# A CronJob name over 52 characters is rejected by the API server partway
# through an upgrade, because the controller appends a timestamp to derive Job
# names. "mgmt-cert-sync-" is 15, so the edge name below takes it to 57.
cat >"$V/neg-mgmt-certsync-cronjob-name-too-long.yaml" <<'EOF'
edges:
  - name: edge-with-a-name-long-enough-to-overflow-it
    s3SecretRef: edge-long-s3
    exposure: sni
EOF

# -- edge ---------------------------------------------------------------------
printf 'upload:\n  mode: both\n'                          >"$V/neg-edge-bad-mode.yaml"
# dataPolicy.reporter.interval must be whole seconds >= 60. 0 sweeps back to
# back (no CPU limit caps it); a unit string reads as 0 where
# DataPolicyReporterSilent sizes its window, so 30m+ would look silent.
printf 'dataPolicy:\n  reporter:\n    interval: 0\n'      >"$V/neg-edge-reporter-interval-0.yaml"
printf 'dataPolicy:\n  reporter:\n    interval: 5m\n'     >"$V/neg-edge-reporter-interval-unit.yaml"
# Numbers over a day, including ones toString would write in exponent form.
printf 'dataPolicy:\n  reporter:\n    interval: 1000000\n' >"$V/neg-edge-reporter-interval-1e6.yaml"
printf 'dataPolicy:\n  reporter:\n    interval: 1e20\n'    >"$V/neg-edge-reporter-interval-1e20.yaml"
# perSiteBuckets derives <bucketPrefix>-<clusterLabel>, which is safe and is
# now the normal path — so an empty bucket alone is no longer an error. What
# must still be refused is the SHARED-bucket layout with no explicit name: a
# defaulted shared bucket is the original isolation bug, because SeaweedFS
# scopes identities per bucket with no prefix scoping, so every site sharing
# one bucket can read and delete every other site's staged imaging.
# S3 staging is the tier-2 chart (main branch). This branch refuses it by name.
printf 'upload:\n  mode: s3\n'                            >"$V/neg-edge-mode-s3.yaml"
# XNATResourceIncompleteAndStuck's threshold is derived from this value, so a
# non-positive loop is a division by zero at render time rather than a slow
# poll. Needs the observability stack on, since the guard lives beside the rules.
printf 'upload:\n  direct:\n    loop: 0\n'                 >"$V/neg-edge-upload-loop-zero.yaml"
# ReclaimerNotSucceeding compares alertAfter with the time since the last
# successful run, so it must exceed 2 x the schedule period + deadlineSeconds:
# one failed run then a slow success already goes that long. forever/never/
# empty ("-", no limit) and 0 are refused too. Needs the observability stack
# on, like the loop guard above.
# 1h: under the hourly floor (2h50m). six-hourly-3h: the default 3h, left as
# it is when the schedule is slowed, which would mail every cycle.
printf 'dataPolicy:\n  derived:\n    stagedReclaimer:\n      alertAfter: 1h\n' >"$V/neg-edge-reclaimer-alert-after-1h.yaml"
printf 'dataPolicy:\n  derived:\n    stagedReclaimer:\n      schedule: "17 */6 * * *"\n' >"$V/neg-edge-reclaimer-six-hourly-3h.yaml"
for w in forever never '""' 0 30m; do
  n="$(printf '%s' "$w" | tr -d '"')"; n="${n:-empty}"
  printf 'dataPolicy:\n  derived:\n    stagedReclaimer:\n      alertAfter: %s\n' "$w" \
    >"$V/neg-edge-reclaimer-alert-after-$n.yaml"
done
printf 'deid:\n  policyReviewed: false\n'                  >"$V/neg-edge-deid-not-reviewed.yaml"
# The pre-0.6.0 path. Accepting it as an alias would leave the very confusion
# the move exists to end, so it must fail and name the new key.
printf 'orthanc:\n  deid:\n    policyReviewed: true\n' >"$V/neg-edge-deid-moved-key.yaml"
printf 'orthanc:\n  deid:\n    aetMap: null\n'            >"$V/neg-edge-deid-empty-aetmap.yaml"
printf 'orthanc:\n  deid:\n    profile: null\n'           >"$V/neg-edge-deid-empty-profile.yaml"

# Two de-identification engines at once. The Lua hook strips on arrival, so
# accessionflow would then de-identify already-pseudonymous data and record the
# pseudonyms in the reid mapping as if they were the originals.
printf 'deid:\n  engine: ingset\n' >"$V/neg-edge-deid-bad-engine.yaml"

# ais-deid with nothing to mount: the volume renders with an empty source and
# the pod sits in CreateContainerConfigError on the edge.
printf 'deid:\n  engine: ingest\ningest:\n  assign:\n    tagMapping: {project: StudyID, subject: PSEUDONYM_TAG, session: PSEUDONYM_SESSION_TAG}\n  deidentify:\n    specConfigMap: ""\n' >"$V/neg-edge-deid-no-specs.yaml"

# Neither engine, unacknowledged: identifiable data would reach XNAT unchanged.
printf 'deid:\n  engine: none\n  policyReviewed: false\n' >"$V/neg-edge-deid-no-engine.yaml"

# A spec ConfigMap with no key->path mapping: the recipes mount flat, accessionflow
# matches none of them, and every session is skipped.
printf 'deid:\n  engine: ingest\ningest:\n  assign:\n    tagMapping: {project: StudyID, subject: PSEUDONYM_TAG, session: PSEUDONYM_SESSION_TAG}\n  deidentify:\n    specConfigMap: specs\n    specFiles: {}\n' >"$V/neg-edge-deid-no-specfiles.yaml"
printf 'orthanc:\n  deid:\n    existingSaltSecret: ""\n'  >"$V/neg-edge-deid-no-salt.yaml"
# The REST API on a node port with no login; and an expose.http word the chart
# does not know (it used to fall back to ClusterIP with no message).
printf 'orthanc:\n  auth:\n    enabled: false\n  expose:\n    http: nodePort\n' >"$V/neg-edge-orthanc-http-noauth.yaml"
printf 'orthanc:\n  expose:\n    http: NodePort\n' >"$V/neg-edge-orthanc-http-word.yaml"

# The migration guards, which are the upgrade path for every existing site and
# execute exactly once each, in anger. Nothing had ever run them.
printf 'orthanc:\n  deid:\n    enabled: true\n'      >"$V/neg-edge-deid-legacy-orthanc-key.yaml"
printf 'ingest:\n  deidentify:\n    enabled: true\n' >"$V/neg-edge-deid-legacy-ingest-key.yaml"
# The attach stage is refused until it is built properly.
printf 'ingest:\n  associate:\n    enabled: true\n' >"$V/neg-edge-associate-enabled.yaml"

# onDeidentified is satisfied by the deidentify stage unlinking its own input,
# so it is meaningless when that stage does not render.
printf 'deid:\n  engine: orthanc\ndataPolicy:\n  derived:\n    assigned:\n      reclaim: onDeidentified\n' >"$V/neg-edge-reclaim-ondeid-no-stage.yaml"
printf 'dataPolicy:\n  derived:\n    assigned:\n      reclaim: onAssigned\n' >"$V/neg-edge-reclaim-onassigned-on-assigned.yaml"
printf 'dataPolicy:\n  derived:\n    grouped:\n      reclaim: onUploaded\n      location: /data/custom\n' >"$V/neg-edge-reclaim-onuploaded-on-grouped.yaml"
printf 'dataPolicy:\n  derived:\n    assigned:\n      location: /data/assigned-x\n' >"$V/neg-edge-reclaim-onuploaded-moved-assigned.yaml"

# annotate on with an empty extract map: the CLI requires --extract (guard from review).
printf 'ingest:\n  annotate:\n    enabled: true\n    extract: {}\n' >"$V/neg-edge-annotate-empty-extract.yaml"
# deidentify reads /data/annotated, so assigned onDeidentified can never be satisfied.
printf 'deid:\n  engine: ingest\ndataPolicy:\n  derived:\n    assigned:\n      reclaim: onDeidentified\ningest:\n  annotate:\n    enabled: true\n    extract: {ci_test_field: CI_TEST_SPECIFIER}\n' >"$V/neg-edge-annotate-assigned-ondeid.yaml"
printf 'deid:\n  engine: ingest\ndataPolicy:\n  derived:\n    assigned:\n      reclaim: auto\n    annotated:\n      reclaim: onDeidentified\n      minAge: 1d\ningest:\n  annotate:\n    enabled: true\n    extract: {ci_test_field: CI_TEST_SPECIFIER}\n' >"$V/neg-edge-annotate-ondeid-minage.yaml"
printf 'dataPolicy:\n  derived:\n    assigned:\n      reclaim: auto\n    annotated:\n      reclaim: onDeidentified\ningest:\n  annotate:\n    enabled: true\n    extract: {ci_test_field: CI_TEST_SPECIFIER}\n' >"$V/neg-edge-annotate-ondeid-no-ingest.yaml"
printf 'deid:\n  engine: ingest\ndataPolicy:\n  derived:\n    assigned:\n      reclaim: auto\n    annotated:\n      reclaim: onUploaded\ningest:\n  annotate:\n    enabled: true\n    extract: {ci_test_field: CI_TEST_SPECIFIER}\n' >"$V/neg-edge-annotate-onuploaded-not-terminal.yaml"

# onUploaded needs a marker that only an s3-uploader writes, and this branch has
# no s3-uploader. The condition could never come true, so the tree would be kept
# for ever while the policy read as if it were being cleaned.
printf 'upload:\n  mode: direct\ndataPolicy:\n  derived:\n    deidentified:\n      reclaim: onUploaded\n' >"$V/neg-edge-reclaim-deid-onuploaded.yaml"

# Under the package stage the uploader reads /data/packaged, so onUploaded can
# never be satisfied for /data/deidentified.
printf 'ingest:\n  package:\n    enabled: true\n' >"$V/neg-edge-reclaim-deid-onuploaded-package.yaml"
# onPackaged is satisfied by the package stage unlinking its input, so it is
# meaningless when that stage does not render.
printf 'dataPolicy:\n  derived:\n    deidentified:\n      reclaim: onPackaged\n' >"$V/neg-edge-reclaim-onpackaged-no-stage.yaml"
printf 'dataPolicy:\n  derived:\n    deidentified:\n      minAge: 1d\n' >"$V/neg-edge-reclaim-onpackaged-minage.yaml"

# A recovery window on a tree the stage deletes at handoff can never elapse.
# Also the only live exercise of the durationSeconds/int64 path in that guard.
cat >"$V/neg-edge-reclaim-ondeid-minage.yaml" <<'EOF'
deid:
  engine: ingest
dataPolicy:
  derived:
    assigned:
      reclaim: onDeidentified
      minAge: 1d
ingest:
  assign:
    tagMapping: {project: StudyID, subject: PSEUDONYM_TAG, session: PSEUDONYM_SESSION_TAG}
  deidentify:
    specs:
      "__default__/medimage/dicom-series": |
        FORMAT dicom
EOF

# A recovery window longer than the CronJob's own minAge. data-policy hands the
# deidentified tree to the staged-reclaimer, so TREE_MIN_AGE must carry 7d to it
# (runtime-templates.sh checks the value against stages.tsv).
cat >"$V/edge-tree-minage.yaml" <<'EOF'
dataPolicy:
  derived:
    deidentified:
      minAge: 7d
EOF

cat >"$V/neg-edge-deid-no-facilitybackup.yaml" <<'EOF'
storage:
  facilityBackup:
    enabled: false
EOF

# The routing tags only the Lua hook writes, with the Lua hook not selected:
# every session lands in __invalid__ still carrying its PHI. The old
# orphaned-toProcessLabel case is gone because the chart now derives that label
# from the engine, so it cannot be left dangling.
cat >"$V/neg-edge-deid-lua-tags.yaml" <<'EOF'
deid:
  engine: ingest
dataPolicy:
  derived:
    assigned:
      reclaim: onDeidentified
ingest:
  # EXPLICIT NOW, and that is the point of this case. The chart default used to
  # BE the ClinicalTrial* triple, so an ingest-engine fixture reached this guard
  # by doing nothing. The default is now the modality tags, so a site only trips
  # this guard by leaving the old values behind after switching engines, which is
  # exactly the mistake it exists to catch. The fixture has to state them.
  assign:
    tagMapping:
      project: ClinicalTrialProtocolID
      subject: ClinicalTrialSubjectID
      session: ClinicalTrialTimePointID
  deidentify:
    specs:
      "__default__/medimage/dicom-series": |
        FORMAT dicom
EOF

# Reclaiming the operator's only copy.
cat >"$V/neg-mgmt-podlogfiles-retain.yaml" <<'EOF'
dataPolicy:
  telemetry:
    podLogFiles: {retain: 14d}
EOF

cat >"$V/neg-mgmt-quarantine-retain.yaml" <<'EOF'
dataPolicy:
  originals:
    quarantine:
      retain: 90d
EOF

cat >"$V/neg-mgmt-telemetry-retain.yaml" <<'EOF'
dataPolicy:
  telemetry:
    prometheus: {retain: 90d}
EOF

cat >"$V/neg-edge-grouped-minage.yaml" <<'EOF'
dataPolicy:
  derived:
    grouped:
      minAge: 3600
EOF

# An unparseable duration must FAIL the render, never default to 0. Zero would
# read as "expire immediately", which on an originals stage means discarding the
# archive of record because someone typed "7 days" instead of "7d".
cat >"$V/neg-edge-bad-duration.yaml" <<'EOF'
dataPolicy:
  derived:
    assigned:
      minAge: "7 days"
EOF

# 11 digits, the first length refused. Nothing else fails on overflow: atoi
# saturates at MaxInt64 and mul wraps int64 (20 nines + "d" rendered -86400),
# and the engine reads a negative minAge as 0. The cap sits well below both.
cat >"$V/neg-edge-duration-11-digits.yaml" <<'EOF'
dataPolicy:
  derived:
    assigned:
      minAge: "12345678901s"
EOF

# Same guard on the management side. Both charts read the SAME dataPolicy block
# from the site file, so a duration the two disagree about would mean the edge
# and the reclaimer enforcing different windows from one line of config.
cat >"$V/neg-mgmt-bad-duration.yaml" <<'EOF'
dataPolicy:
  originals:
    quarantine:
      alertAfter: "one day"
EOF

cat >"$V/neg-edge-filedrop-reclaim.yaml" <<'EOF'
dataPolicy:
  enabled: true
  originals:
    fileDrop:
      reclaim: onIngested
ingest:
  fileDrop:
    enabled: true
EOF

printf 'hostAliases:\n  mgmtNodeIP: ""\n'                 >"$V/neg-edge-hostaliases-no-ip.yaml"
printf 'clusterLabel: ""\n'                               >"$V/neg-edge-no-clusterlabel.yaml"

# Orthanc auth on with nothing to authenticate against. The deployment mounts
# existingSecret non-optionally, so an empty name fails as a volume error
# rather than as an auth error.
cat >"$V/neg-edge-auth-no-secret.yaml" <<'EOF'
orthanc:
  auth:
    enabled: true
    existingSecret: ""
EOF

# accessionflow's Orthanc grouping accepts ONLY hardlink_or_copy and raises
# NotImplementedError at RUN TIME for anything else, so without this guard the
# pod renders, starts and then CrashLoops with a message that never names the
# setting that caused it.
printf 'ingest:\n  orthancGroup:\n    copyMode: copy\n' >"$V/neg-edge-orthanc-copymode.yaml"

# The same requirement under the OTHER engine. The Lua hook archives and
# quarantines whatever the engine is, so disabling the volume drops instances
# under ingest exactly as it does under orthanc. This case exists because the
# guard used to be gated on engine==orthanc and was therefore unreachable from
# the default configuration.
cat >"$V/neg-edge-ingest-no-facilitybackup.yaml" <<'EOF'
deid:
  engine: ingest
dataPolicy:
  derived:
    assigned:
      reclaim: onDeidentified
storage:
  facilityBackup:
    enabled: false
ingest:
  deidentify:
    specs:
      "__default__/medimage/dicom-series": |
        FORMAT dicom
        %header
        REMOVE PatientName
EOF

# The same two secrets under the DEFAULT engine. Both guards used to be gated on
# deid.engine=orthanc while the values they protect are mounted on conditions
# that have nothing to do with the engine, so neither was reachable from the
# configuration a new site actually installs.
cat >"$V/neg-edge-ingest-no-authsecret.yaml" <<'EOF'
orthanc:
  auth:
    enabled: true
    existingSecret: ""
EOF

cat >"$V/neg-edge-ingest-no-salt.yaml" <<'EOF'
orthanc:
  deid:
    existingSaltSecret: ""
EOF


# Alerts that go nowhere. Empty emailTo renders Alertmanager with receiver
# "null": every rule fires and nothing is delivered, which looks like health.
printf 'observability:\n  enabled: true\n  stack:\n    enabled: true\n    alerting:\n      emailTo: ""\n      smtpHost: smtp.example.org\n' >"$V/neg-edge-no-emailto.yaml"
printf 'observability:\n  enabled: true\n  stack:\n    enabled: true\n    alerting:\n      emailTo: ops@example.org\n      smtpHost: ""\n' >"$V/neg-edge-no-smtphost.yaml"

# Recipes for an engine that is not selected. deid.engine defaults to orthanc, so
# this is what a site gets by pasting specs into values.yaml and changing nothing
# else: the ConfigMap and the deidentify stage are both gated on the engine, so
# helm succeeds and the recipe is silently never mounted.
cat >"$V/neg-edge-specs-wrong-engine.yaml" <<'EOF'
ingest:
  deidentify:
    specs:
      __default__/medimage/dicom-series: |
        REMOVE PatientBirthDate
EOF

# -- the deid profile is a contract with assign, not only a privacy policy -----
# Removing one ClinicalTrial* tag is the plausible mistake: they read as trial
# bookkeeping, so tightening a profile invites deleting them. Nothing fails at
# deid time; every session stalls at assign afterwards.
cat >"$V/neg-edge-deid-missing-trial-tag.yaml" <<'EOF'
orthanc:
  deid:
    profile:
      Replace:
        # EXPLICIT null, not omission. Helm MERGES maps, so an overlay that
        # simply leaves the tag out inherits the base's value and the case
        # renders — which is how this fixture first passed while testing
        # nothing. null is the only way a values file deletes an inherited key.
        ClinicalTrialSubjectID: null
EOF

# -- the AE title map names the XNAT project ----------------------------------
cat >"$V/neg-edge-aetmap-no-project.yaml" <<'EOF'
orthanc:
  deid:
    aetMap:
      # A SECOND AE title, not an edit of the base's. Overlaying
      # `SIEMENS_3T: {}` merges into the base entry and keeps its project, so
      # the fixture rendered. The guard walks every entry, so an added one
      # with no project is what actually exercises it — and it mirrors the
      # real mistake: appending a modality and forgetting its project.
      SIEMENS_3T: {project: CI_RESEARCH}
      GE_MR750: {}
EOF

# A space and a dot: both are rejected by XNAT, per session, at upload time —
# long after the study has been de-identified and grouped.
cat >"$V/neg-edge-aetmap-bad-project.yaml" <<'EOF'
orthanc:
  deid:
    aetMap:
      SIEMENS_3T: {project: "my project.1"}
EOF

# -- Grafana is reachable ONLY by NodePort on tier-1 --------------------------
cat >"$V/neg-edge-grafana-nodeport-range.yaml" <<'EOF'
observability:
  stack:
    enabled: true
    alerting:
      emailTo: ops@example.org
      smtpHost: smtp.example.org
  enabled: true
kube-prometheus-stack:
  grafana:
    service:
      nodePort: 8080
EOF

# -- ruler -> Alertmanager, two subchart blocks with nothing tying them --------
# Overriding only the fullnameOverride leaves the ruler posting every log-based
# alert to a name that no longer resolves. Nothing looks unhealthy.
cat >"$V/neg-edge-ruler-am-drift.yaml" <<'EOF'
observability:
  stack:
    enabled: true
    alerting:
      emailTo: ops@example.org
      smtpHost: smtp.example.org
  enabled: true
kube-prometheus-stack:
  fullnameOverride: obs
EOF


# =============================================================================
# Case tables
# =============================================================================
# Format, tab-separated:
#   positive   name <TAB> chart-dir <TAB> space-separated values basenames
#   negative   name <TAB> chart-dir <TAB> values basenames <TAB> expected text
#
# The expected text is matched against the COMBINED stdout+stderr of
# `helm template`. It is a distinctive fragment of the guard's own message —
# long enough that a different guard firing cannot satisfy it by accident.

# Orthanc auth ON with a populated Secret: the shape a site that turns auth on
# actually runs. Without this, the only auth coverage was the negative empty-secret
# case, so nothing exercised the credential wiring that makes auth work.
cat >"$V/edge-auth-on.yaml" <<'EOF'
orthanc:
  auth:
    enabled: true
    existingSecret: orthanc-credentials
EOF

# THE COMBINATION EVERY SHIPPED SITE ACTUALLY RUNS, which until now no fixture
# did. edge-base's profile rewrites only PatientName and the three
# ClinicalTrial* tags, so StudyID survives de-identification there and reading
# it resolves what the modality wrote. Every sites/*/values.yaml under
# deid.engine=orthanc ALSO rewrites StudyID, AccessionNumber and PatientID to
# strip identity, and that is the shape that misroutes.
#
# MEASURED on a fresh tier-1 install of sites/stream-2-ab-dev before the guard
# existed: 531 instances staged as
#   assigned/A9BB5B6D36EE.test_project-0A326BB4F373.A9BB5B6D36EE
# and the uploader then failed every pass with "Project 'A9BB5B6D36EE' does not
# exist on XNAT". Nothing in the suite rendered that combination, so nothing
# could report it.
cat >"$V/edge-deid-site-profile.yaml" <<'EOF'
orthanc:
  deid:
    profile:
      Replace:
        StudyID: "${SessionHash}"
        AccessionNumber: "${SessionHash}"
        PatientID: "${ProjectCode}-${SubjectHash}"
EOF

# The same profile with the mapping named EXPLICITLY the way every affected site
# inherited it. It has to be explicit now: the derived default is correct under
# this engine, so the mistake is no longer reachable by omission, which is the
# point of deriving it. project resolves to the SessionHash rather than failing,
# so only a render-time guard catches it.
cat >"$V/neg-edge-assign-tag-crossed.yaml" <<'EOF'
orthanc:
  deid:
    profile:
      Replace:
        StudyID: "${SessionHash}"
        AccessionNumber: "${SessionHash}"
        PatientID: "${ProjectCode}-${SubjectHash}"
ingest:
  assign:
    tagMapping:
      project: StudyID
      subject: PatientID
      session: AccessionNumber
EOF

# Exercise the local alert stack with its direct uploader, including overrides.
cat >"$V/edge-upload-custom.yaml" <<'EOF'
fullnameOverride: custom
namespace: upload-custom
EOF

# Distinct stage settings catch values wired to the wrong container. Partial
# settings MERGE with the chart defaults: only the keys a site names change.
cat >"$V/edge-stage-resources.yaml" <<'EOF'
ingest:
  orthancGroup:
    resources:
      requests: {cpu: 101m, memory: 301Mi}
      limits: {cpu: 901m, memory: 1301Mi}
  fileDrop:
    enabled: true
    resources:
      requests: {cpu: 102m, memory: 302Mi}
      limits: {cpu: 902m, memory: 1302Mi}
  assign:
    resources:
      requests: {memory: 444Mi}
  deidentify:
    resources:
      limits: {cpu: 888m}
EOF
# `null` on one key removes only that default key; the other defaults stay.
cat >"$V/edge-stage-resources-keynull.yaml" <<'EOF'
ingest:
  orthancGroup:
    resources:
      limits: {memory: null}
  assign:
    resources:
      requests: null
EOF
# `resources: null` removes every default of that stage.
cat >"$V/edge-stage-resources-null.yaml" <<'EOF'
ingest:
  orthancGroup:
    resources: null
  fileDrop:
    enabled: true
    resources: null
  assign:
    resources: null
  deidentify:
    resources: null
EOF

# File-drop grouping must initialize assign without waiting for Orthanc.
cat >"$V/edge-assign-filedrop-only.yaml" <<'EOF'
ingest:
  orthancGroup:
    enabled: false
  fileDrop:
    enabled: true
EOF

# Upload owns its configured temporary parent; an empty value keeps the
# application's system temporary-directory default.
cat >"$V/edge-upload-temp-custom.yaml" <<'EOF'
upload:
  direct:
    tempDir: '/data/upload scratch/cache;literal'
EOF
cat >"$V/edge-upload-temp-default.yaml" <<'EOF'
upload:
  direct:
    tempDir: ''
EOF

ci_positive_cases() {
  cat <<'EOF'
mgmt-defaults	charts/mgmt	mgmt-base.yaml
mgmt-k0smotron-external	charts/mgmt	mgmt-base.yaml mgmt-k0smotron-external.yaml
mgmt-two-edges	charts/mgmt	mgmt-base.yaml mgmt-two-edges.yaml
mgmt-sni-exposure	charts/mgmt	mgmt-base.yaml mgmt-sni-exposure.yaml
mgmt-observability-off	charts/mgmt	mgmt-base.yaml mgmt-observability-off.yaml
mgmt-datapolicy-on	charts/mgmt	mgmt-base.yaml mgmt-datapolicy-on.yaml
mgmt-no-seaweedfs	charts/mgmt	mgmt-base.yaml mgmt-no-seaweedfs.yaml
mgmt-shared-bucket	charts/mgmt	mgmt-base.yaml mgmt-shared-bucket.yaml
mgmt-letsencrypt	charts/mgmt	mgmt-base.yaml mgmt-letsencrypt.yaml
mgmt-slack	charts/mgmt	mgmt-base.yaml mgmt-slack.yaml
mgmt-two-edges-datapolicy	charts/mgmt	mgmt-base.yaml mgmt-two-edges.yaml mgmt-datapolicy-on.yaml
edge-defaults	charts/edge	edge-base.yaml
edge-deid-site-profile	charts/edge	edge-base.yaml edge-deid-site-profile.yaml
edge-upload-direct	charts/edge	edge-base.yaml edge-upload-direct.yaml
edge-upload-temp-custom	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-upload-temp-custom.yaml
edge-upload-temp-default	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-upload-temp-default.yaml
edge-upload-ingest-temp-default	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-deid-ingest.yaml edge-upload-temp-default.yaml
edge-deid-ingest-reid-key	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-deid-ingest.yaml edge-reid-key.yaml
edge-upload-direct-no-manifest	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-upload-direct-no-manifest.yaml
edge-upload-alerts	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-obsstack-on.yaml edge-deid-ingest.yaml
edge-upload-alerts-custom	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-obsstack-on.yaml edge-deid-ingest.yaml edge-upload-custom.yaml
edge-observability-on	charts/edge	edge-base.yaml edge-observability-on.yaml
edge-samba-on	charts/edge	edge-base.yaml edge-samba-on.yaml
edge-filedrop-on	charts/edge	edge-base.yaml edge-filedrop-on.yaml
edge-assign-filedrop-only	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-deid-ingest.yaml edge-assign-filedrop-only.yaml
edge-backup-off	charts/edge	edge-base.yaml edge-backup-off.yaml
edge-backup-policy-off	charts/edge	edge-base.yaml edge-backup-policy-off.yaml
edge-datapolicy-on	charts/edge	edge-base.yaml edge-datapolicy-on.yaml
edge-duration-base10	charts/edge	edge-base.yaml edge-datapolicy-on.yaml edge-duration-base10.yaml
edge-duration-padded	charts/edge	edge-base.yaml edge-datapolicy-on.yaml edge-duration-padded.yaml
edge-deid-off	charts/edge	edge-base.yaml edge-deid-off.yaml
edge-cloud	charts/edge	edge-base.yaml edge-cloud.yaml
edge-direct-datapolicy	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-datapolicy-on.yaml
edge-direct-ingest-reclaim	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-datapolicy-on.yaml edge-deid-ingest.yaml
edge-stage-resources	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-datapolicy-on.yaml edge-deid-ingest.yaml edge-stage-resources.yaml
edge-stage-resources-null	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-datapolicy-on.yaml edge-deid-ingest.yaml edge-stage-resources-null.yaml
edge-stage-resources-keynull	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-datapolicy-on.yaml edge-deid-ingest.yaml edge-stage-resources-keynull.yaml
edge-direct-tree-minage	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-datapolicy-on.yaml edge-deid-ingest.yaml edge-tree-minage.yaml
edge-direct-ingest-package	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-datapolicy-on.yaml edge-deid-ingest.yaml edge-deid-ingest-package.yaml
edge-s3-ingest-package	charts/edge	edge-base.yaml edge-datapolicy-on.yaml edge-deid-ingest.yaml edge-deid-ingest-package.yaml
edge-annotate-direct	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-datapolicy-on.yaml edge-annotate.yaml
edge-annotate-ingest	charts/edge	edge-base.yaml edge-upload-direct.yaml edge-datapolicy-on.yaml edge-deid-ingest.yaml edge-annotate.yaml
edge-obsstack-on	charts/edge	edge-base.yaml edge-obsstack-on.yaml
edge-reporter-off	charts/edge	edge-base.yaml edge-obsstack-on.yaml edge-reporter-off.yaml
edge-reclaimer-six-hourly	charts/edge	edge-base.yaml edge-obsstack-on.yaml edge-reclaimer-six-hourly.yaml
edge-reporter-interval-3600	charts/edge	edge-base.yaml edge-obsstack-on.yaml edge-reporter-interval-3600.yaml
edge-auth-on	charts/edge	edge-base.yaml edge-auth-on.yaml
edge-auth-on-datapolicy	charts/edge	edge-base.yaml edge-auth-on.yaml edge-datapolicy-on.yaml
edge-everything-on	charts/edge	edge-base.yaml edge-observability-on.yaml edge-samba-on.yaml edge-filedrop-on.yaml edge-datapolicy-on.yaml
EOF
}

ci_negative_cases() {
  cat <<'EOF'
neg-edge-assign-tag-crossed	charts/edge	edge-base.yaml neg-edge-assign-tag-crossed.yaml	crosses the de-identification
neg-mgmt-no-domain	charts/mgmt	mgmt-base.yaml neg-mgmt-no-domain.yaml	domain.internal must be set
neg-mgmt-no-nodeip	charts/mgmt	mgmt-base.yaml neg-mgmt-no-nodeip.yaml	domain.mgmtNodeIP must be set
neg-mgmt-duplicate-edges	charts/mgmt	mgmt-base.yaml neg-mgmt-duplicate-edges.yaml	duplicate edge name
neg-mgmt-edge-no-name	charts/mgmt	mgmt-base.yaml neg-mgmt-edge-no-name.yaml	needs a name
neg-mgmt-edge-no-s3secret	charts/mgmt	mgmt-base.yaml neg-mgmt-edge-no-s3secret.yaml	has no s3SecretRef
neg-mgmt-edge-name-not-label	charts/mgmt	mgmt-base.yaml neg-mgmt-edge-name-not-label.yaml	is not a DNS-1123 label
neg-mgmt-edge-no-nodeport	charts/mgmt	mgmt-base.yaml neg-mgmt-edge-no-nodeport.yaml	has no apiNodePort
neg-mgmt-nodeport-out-of-range	charts/mgmt	mgmt-base.yaml neg-mgmt-nodeport-out-of-range.yaml	outside the cluster's NodePort range
neg-mgmt-nodeport-collision	charts/mgmt	mgmt-base.yaml neg-mgmt-nodeport-collision.yaml	is requested by both
neg-mgmt-bad-exposure	charts/mgmt	mgmt-base.yaml neg-mgmt-bad-exposure.yaml	has exposure
neg-mgmt-sni-with-nodeport	charts/mgmt	mgmt-base.yaml neg-mgmt-sni-with-nodeport.yaml	is exposure: sni but also sets
neg-mgmt-duplicate-hostname	charts/mgmt	mgmt-base.yaml neg-mgmt-duplicate-hostname.yaml	is claimed by both
neg-mgmt-fleetwide-hostnames	charts/mgmt	mgmt-base.yaml neg-mgmt-fleetwide-hostnames.yaml	no longer read
neg-mgmt-vector-loki-wrong-ns	charts/mgmt	mgmt-base.yaml neg-mgmt-vector-loki-wrong-ns.yaml	but this release installs Loki into
neg-mgmt-vector-loki-wrong-svc	charts/mgmt	mgmt-base.yaml neg-mgmt-vector-loki-wrong-svc.yaml	but this release's Loki Service is
neg-mgmt-loki-s3-no-seaweedfs	charts/mgmt	mgmt-base.yaml neg-mgmt-loki-s3-no-seaweedfs.yaml	requires seaweedfs.enabled=true
neg-mgmt-no-emailto	charts/mgmt	mgmt-base.yaml neg-mgmt-no-emailto.yaml	emailTo is empty
neg-mgmt-no-smtphost	charts/mgmt	mgmt-base.yaml neg-mgmt-no-smtphost.yaml	smtpHost is empty
neg-mgmt-no-xnatsecret	charts/mgmt	mgmt-base.yaml neg-mgmt-no-xnatsecret.yaml	xnatSecretRef must name a Secret
neg-mgmt-k0smotron-emptydir	charts/mgmt	mgmt-base.yaml neg-mgmt-k0smotron-emptydir.yaml	persistence.type=emptyDir
neg-mgmt-le-no-email	charts/mgmt	mgmt-base.yaml neg-mgmt-le-no-email.yaml	requires certManager.acme.email
neg-mgmt-le-no-dns01	charts/mgmt	mgmt-base.yaml neg-mgmt-le-no-dns01.yaml	DNS-01 solver
neg-mgmt-le-staging-prod-url	charts/mgmt	mgmt-base.yaml neg-mgmt-le-staging-prod-url.yaml	still points at the PRODUCTION directory
neg-mgmt-ca-commonname	charts/mgmt	mgmt-base.yaml neg-mgmt-ca-commonname.yaml	certManager.ca.commonName
neg-mgmt-ca-bad-mode	charts/mgmt	mgmt-base.yaml neg-mgmt-ca-bad-mode.yaml	certManager.ca.mode must be
neg-mgmt-ca-intermediate-no-secret	charts/mgmt	mgmt-base.yaml neg-mgmt-ca-intermediate-no-secret.yaml	intermediate.secretRef is empty
neg-mgmt-no-cm-namespace	charts/mgmt	mgmt-base.yaml neg-mgmt-no-cm-namespace.yaml	clusterResourceNamespace is empty
neg-mgmt-no-sslpassthrough	charts/mgmt	mgmt-base.yaml neg-mgmt-no-sslpassthrough.yaml	sslPassthrough=false
neg-mgmt-reclaimer-no-uploader	charts/mgmt	mgmt-base.yaml neg-mgmt-reclaimer-no-uploader.yaml	xnatUpload.enabled=false
neg-mgmt-reclaimer-no-seaweedfs	charts/mgmt	mgmt-base.yaml neg-mgmt-reclaimer-no-seaweedfs.yaml	seaweedfs.enabled=false
neg-mgmt-am-configsecret	charts/mgmt	mgmt-base.yaml neg-mgmt-am-configsecret.yaml	configSecret must be
neg-mgmt-am-smtp-not-mounted	charts/mgmt	mgmt-base.yaml neg-mgmt-am-smtp-not-mounted.yaml	alertmanagerSpec.secrets must include
neg-mgmt-grafana-secret-mismatch	charts/mgmt	mgmt-base.yaml neg-mgmt-grafana-secret-mismatch.yaml	generated random password
neg-mgmt-loki-ruler-not-mounted	charts/mgmt	mgmt-base.yaml neg-mgmt-loki-ruler-not-mounted.yaml	extraVolumes must mount
neg-mgmt-prom-release-label	charts/mgmt	mgmt-base.yaml neg-mgmt-prom-release-label.yaml	would load none
neg-mgmt-certsync-no-secrets	charts/mgmt	mgmt-base.yaml neg-mgmt-certsync-no-secrets.yaml	certSync.secrets is empty
neg-mgmt-certsync-schedule-macro	charts/mgmt	mgmt-base.yaml neg-mgmt-certsync-schedule-macro.yaml	must be a 5-field cron expression
neg-mgmt-certsync-schedule-weekly	charts/mgmt	mgmt-base.yaml neg-mgmt-certsync-schedule-weekly.yaml	runs less often than daily
neg-mgmt-certsync-no-destination	charts/mgmt	mgmt-base.yaml neg-mgmt-certsync-no-destination.yaml	needs source.name, destination.namespace
neg-mgmt-certsync-no-keys	charts/mgmt	mgmt-base.yaml neg-mgmt-certsync-no-keys.yaml	has no `keys` map
neg-mgmt-certsync-s3-name-mismatch	charts/mgmt	mgmt-base.yaml neg-mgmt-certsync-s3-name-mismatch.yaml	but that edge's s3SecretRef is
neg-mgmt-certsync-ca-wrong-ns	charts/mgmt	mgmt-base.yaml neg-mgmt-certsync-ca-wrong-ns.yaml	but cert-manager writes it into
neg-mgmt-certsync-tls-key	charts/mgmt	mgmt-base.yaml neg-mgmt-certsync-tls-key.yaml	copies key tls.key out of
neg-mgmt-certsync-delimiter-in-name	charts/mgmt	mgmt-base.yaml neg-mgmt-certsync-delimiter-in-name.yaml	contains one of | , =
neg-mgmt-certsync-delimiter-in-key	charts/mgmt	mgmt-base.yaml neg-mgmt-certsync-delimiter-in-key.yaml	key mapping ca.crt=ca.crt=x
neg-mgmt-certsync-cronjob-name-too-long	charts/mgmt	mgmt-base.yaml neg-mgmt-certsync-cronjob-name-too-long.yaml	the API server rejects CronJob names over 52
neg-mgmt-loki-mtls-no-certsync	charts/mgmt	mgmt-base.yaml neg-mgmt-loki-mtls-no-certsync.yaml	but certSync.enabled=false
neg-mgmt-loki-mtls-no-client-cert	charts/mgmt	mgmt-base.yaml neg-mgmt-loki-mtls-no-client-cert.yaml	no certSync.secrets entry copies
neg-edge-bad-mode	charts/edge	edge-base.yaml neg-edge-bad-mode.yaml	upload.mode must be
neg-edge-reporter-interval-0	charts/edge	edge-base.yaml neg-edge-reporter-interval-0.yaml	dataPolicy.reporter.interval must be whole seconds
neg-edge-reporter-interval-unit	charts/edge	edge-base.yaml neg-edge-reporter-interval-unit.yaml	dataPolicy.reporter.interval must be whole seconds
neg-edge-reporter-interval-1e6	charts/edge	edge-base.yaml neg-edge-reporter-interval-1e6.yaml	dataPolicy.reporter.interval must be whole seconds, 60 to 86400
neg-edge-reporter-interval-1e20	charts/edge	edge-base.yaml neg-edge-reporter-interval-1e20.yaml	dataPolicy.reporter.interval must be whole seconds, 60 to 86400
neg-edge-mode-s3	charts/edge	edge-base.yaml neg-edge-mode-s3.yaml	use the main branch (tier-2)
neg-edge-upload-loop-zero	charts/edge	edge-base.yaml edge-obsstack-on.yaml neg-edge-upload-loop-zero.yaml	upload.direct.loop must be a positive number of seconds
neg-edge-reclaimer-alert-after-forever	charts/edge	edge-base.yaml edge-obsstack-on.yaml neg-edge-reclaimer-alert-after-forever.yaml	stagedReclaimer.alertAfter must be longer than
neg-edge-reclaimer-alert-after-never	charts/edge	edge-base.yaml edge-obsstack-on.yaml neg-edge-reclaimer-alert-after-never.yaml	stagedReclaimer.alertAfter must be longer than
neg-edge-reclaimer-alert-after-empty	charts/edge	edge-base.yaml edge-obsstack-on.yaml neg-edge-reclaimer-alert-after-empty.yaml	stagedReclaimer.alertAfter must be longer than
neg-edge-reclaimer-alert-after-0	charts/edge	edge-base.yaml edge-obsstack-on.yaml neg-edge-reclaimer-alert-after-0.yaml	stagedReclaimer.alertAfter must be longer than
neg-edge-reclaimer-alert-after-30m	charts/edge	edge-base.yaml edge-obsstack-on.yaml neg-edge-reclaimer-alert-after-30m.yaml	stagedReclaimer.alertAfter must be longer than
neg-edge-reclaimer-alert-after-1h	charts/edge	edge-base.yaml edge-obsstack-on.yaml neg-edge-reclaimer-alert-after-1h.yaml	must be longer than 10200s
neg-edge-reclaimer-six-hourly-3h	charts/edge	edge-base.yaml edge-obsstack-on.yaml neg-edge-reclaimer-six-hourly-3h.yaml	must be longer than 46200s
neg-edge-deid-not-reviewed	charts/edge	edge-base.yaml neg-edge-deid-not-reviewed.yaml	requires deid.policyReviewed=true
neg-edge-deid-moved-key	charts/edge	edge-base.yaml neg-edge-deid-moved-key.yaml	has MOVED to deid.policyReviewed
neg-edge-deid-empty-aetmap	charts/edge	edge-base.yaml neg-edge-deid-empty-aetmap.yaml	aetMap is empty
neg-edge-deid-bad-engine	charts/edge	edge-base.yaml neg-edge-deid-bad-engine.yaml	must be one of orthanc, ingest or none
neg-edge-deid-no-specs	charts/edge	edge-base.yaml neg-edge-deid-no-specs.yaml	no recipes are configured
neg-edge-deid-no-engine	charts/edge	edge-base.yaml neg-edge-deid-no-engine.yaml	deid.engine=none, so nothing in this pipeline de-identifies
neg-edge-deid-no-specfiles	charts/edge	edge-base.yaml neg-edge-deid-no-specfiles.yaml	specFiles is empty
neg-edge-deid-empty-profile	charts/edge	edge-base.yaml neg-edge-deid-empty-profile.yaml	profile is empty
neg-edge-deid-no-salt	charts/edge	edge-base.yaml neg-edge-deid-no-salt.yaml	existingSaltSecret is empty
neg-edge-orthanc-http-noauth	charts/edge	edge-base.yaml neg-edge-orthanc-http-noauth.yaml	puts the Orthanc REST API on a node port with no login
neg-edge-orthanc-http-word	charts/edge	edge-base.yaml neg-edge-orthanc-http-word.yaml	orthanc.expose.http must be ClusterIP or nodePort
neg-edge-deid-legacy-orthanc-key	charts/edge	edge-base.yaml neg-edge-deid-legacy-orthanc-key.yaml	has been replaced by the single key
neg-edge-deid-legacy-ingest-key	charts/edge	edge-base.yaml neg-edge-deid-legacy-ingest-key.yaml	has been replaced by the single key
neg-edge-associate-enabled	charts/edge	edge-base.yaml neg-edge-associate-enabled.yaml	is not supported yet
neg-edge-reclaim-ondeid-no-stage	charts/edge	edge-base.yaml neg-edge-reclaim-ondeid-no-stage.yaml	is not ingest
neg-edge-reclaim-onassigned-on-assigned	charts/edge	edge-base.yaml neg-edge-reclaim-onassigned-on-assigned.yaml	is not a word this stage accepts
neg-edge-reclaim-onuploaded-on-grouped	charts/edge	edge-base.yaml neg-edge-reclaim-onuploaded-on-grouped.yaml	is not a word this stage accepts
neg-edge-reclaim-onuploaded-moved-assigned	charts/edge	edge-base.yaml neg-edge-reclaim-onuploaded-moved-assigned.yaml	while the uploader reads
neg-edge-reclaim-ondeid-minage	charts/edge	edge-base.yaml neg-edge-reclaim-ondeid-minage.yaml	is set alongside reclaim=onDeidentified
neg-edge-reclaim-deid-onuploaded	charts/edge	edge-base.yaml neg-edge-reclaim-deid-onuploaded.yaml	with upload.mode=direct
neg-edge-reclaim-deid-onuploaded-package	charts/edge	edge-base.yaml edge-deid-ingest.yaml neg-edge-reclaim-deid-onuploaded-package.yaml	with ingest.package enabled
neg-edge-reclaim-onpackaged-no-stage	charts/edge	edge-base.yaml edge-deid-ingest.yaml neg-edge-reclaim-onpackaged-no-stage.yaml	but the package stage does not render
neg-edge-reclaim-onpackaged-minage	charts/edge	edge-base.yaml edge-deid-ingest.yaml edge-deid-ingest-package.yaml neg-edge-reclaim-onpackaged-minage.yaml	is set alongside reclaim=onPackaged
neg-edge-annotate-empty-extract	charts/edge	edge-base.yaml neg-edge-annotate-empty-extract.yaml	requires at least one ingest.annotate.extract entry
neg-edge-annotate-assigned-ondeid	charts/edge	edge-base.yaml edge-deid-ingest.yaml neg-edge-annotate-assigned-ondeid.yaml	deidentify reads /data/annotated, not /data/assigned
neg-edge-annotate-ondeid-minage	charts/edge	edge-base.yaml edge-deid-ingest.yaml neg-edge-annotate-ondeid-minage.yaml	is set alongside reclaim=onDeidentified on the annotated tree
neg-edge-annotate-ondeid-no-ingest	charts/edge	edge-base.yaml neg-edge-annotate-ondeid-no-ingest.yaml	but deid.engine is not ingest. The deidentify stage does not render
neg-edge-annotate-onuploaded-not-terminal	charts/edge	edge-base.yaml edge-deid-ingest.yaml neg-edge-annotate-onuploaded-not-terminal.yaml	resolves to onUploaded, but the annotated tree
neg-edge-deid-no-facilitybackup	charts/edge	edge-base.yaml neg-edge-deid-no-facilitybackup.yaml	dropped at the front door
neg-edge-deid-lua-tags	charts/edge	edge-base.yaml neg-edge-deid-lua-tags.yaml	still reads project=
neg-edge-filedrop-reclaim	charts/edge	edge-base.yaml neg-edge-filedrop-reclaim.yaml	that directory is the only copy
neg-edge-hostaliases-no-ip	charts/edge	edge-base.yaml neg-edge-hostaliases-no-ip.yaml	hostAliases.mgmtNodeIP is empty
neg-edge-no-clusterlabel	charts/edge	edge-base.yaml neg-edge-no-clusterlabel.yaml	clusterLabel must be set
neg-edge-auth-no-secret	charts/edge	edge-base.yaml neg-edge-auth-no-secret.yaml	existingSecret is empty
neg-edge-bad-duration	charts/edge	edge-base.yaml neg-edge-bad-duration.yaml	is not a duration I can parse
neg-edge-duration-11-digits	charts/edge	edge-base.yaml neg-edge-duration-11-digits.yaml	has more than 10 digits
neg-mgmt-bad-duration	charts/mgmt	mgmt-base.yaml neg-mgmt-bad-duration.yaml	is not a duration I can parse
neg-edge-grouped-minage	charts/edge	edge-base.yaml neg-edge-grouped-minage.yaml	was removed and setting it does nothing
neg-edge-deid-missing-trial-tag	charts/edge	edge-base.yaml neg-edge-deid-missing-trial-tag.yaml	Restore the tag(s) with their
neg-edge-aetmap-no-project	charts/edge	edge-base.yaml neg-edge-aetmap-no-project.yaml	has no project
neg-edge-aetmap-bad-project	charts/edge	edge-base.yaml neg-edge-aetmap-bad-project.yaml	which XNAT will not accept
neg-edge-grafana-nodeport-range	charts/edge	edge-base.yaml neg-edge-grafana-nodeport-range.yaml	outside Kubernetes' node-port range
neg-edge-ruler-am-drift	charts/edge	edge-base.yaml neg-edge-ruler-am-drift.yaml	post every log-based alert to a hostname that does not resolve
neg-mgmt-telemetry-retain	charts/mgmt	mgmt-base.yaml neg-mgmt-telemetry-retain.yaml	were removed: Helm cannot template a subchart
neg-mgmt-podlogfiles-retain	charts/mgmt	mgmt-base.yaml neg-mgmt-podlogfiles-retain.yaml	has no time-based retention
neg-mgmt-quarantine-retain	charts/mgmt	mgmt-base.yaml neg-mgmt-quarantine-retain.yaml	the only supported value is
neg-edge-orthanc-copymode	charts/edge	edge-base.yaml neg-edge-orthanc-copymode.yaml	is not supported
neg-edge-ingest-no-facilitybackup	charts/edge	edge-base.yaml neg-edge-ingest-no-facilitybackup.yaml	dropped at the front door
neg-edge-ingest-no-authsecret	charts/edge	edge-base.yaml neg-edge-ingest-no-authsecret.yaml	orthanc.auth.existingSecret is empty
neg-edge-ingest-no-salt	charts/edge	edge-base.yaml neg-edge-ingest-no-salt.yaml	existingSaltSecret is empty
neg-edge-no-emailto	charts/edge	edge-base.yaml neg-edge-no-emailto.yaml	alerting.emailTo is empty
neg-edge-no-smtphost	charts/edge	edge-base.yaml neg-edge-no-smtphost.yaml	smtpHost is empty
neg-edge-specs-wrong-engine	charts/edge	edge-base.yaml neg-edge-specs-wrong-engine.yaml	is set, but deid.engine=
EOF
}

# Run directly: write the files and list what was defined.
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  echo "values written to $V"
  echo
  echo "positive cases:"; ci_positive_cases | cut -f1 | sed 's/^/  /'
  echo "negative cases:"; ci_negative_cases | cut -f1 | sed 's/^/  /'
fi
