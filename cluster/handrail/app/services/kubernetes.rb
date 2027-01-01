# Reads from Kubernetes. What changes something is done with kubectl, in actions/, so that the page
# can show the command. The account of this app cannot read secrets
module Kubernetes
  ACCOUNT = Pathname("/var/run/secrets/kubernetes.io/serviceaccount")
  PATHS = {
    node: ["/api/v1", "nodes"],
    pod: ["/api/v1", "pods"],
    persistentvolumeclaim: ["/api/v1", "persistentvolumeclaims"],
    deployment: ["/apis/apps/v1", "deployments"],
    statefulset: ["/apis/apps/v1", "statefulsets"],
    daemonset: ["/apis/apps/v1", "daemonsets"],
    cronjob: ["/apis/batch/v1", "cronjobs"],
    job: ["/apis/batch/v1", "jobs"],
    externalsecret: ["/apis/external-secrets.io/v1", "externalsecrets"],
    certificate: ["/apis/cert-manager.io/v1", "certificates"],
    helmrelease: ["/apis/helm.toolkit.fluxcd.io/v2", "helmreleases"],
    gitrepository: ["/apis/source.toolkit.fluxcd.io/v1", "gitrepositories"],
    workflow: ["/apis/argoproj.io/v1alpha1", "workflows"],
    cronworkflow: ["/apis/argoproj.io/v1alpha1", "cronworkflows"],
    homeservice: ["/apis/homecloud.internal/v1alpha1", "homeservices"],
    expiringcredential: ["/apis/homecloud.internal/v1alpha1", "expiringcredentials"],
    maintenancewindow: ["/apis/homecloud.internal/v1alpha1", "maintenancewindows"],
    volumebudget: ["/apis/homecloud.internal/v1alpha1", "volumebudgets"],
    vpnegress: ["/apis/homecloud.internal/v1alpha1", "vpnegresses"]
  }.freeze

  module_function

  def get(kind, name, namespace: nil) = read(path(kind, namespace, name))

  def list(kind, namespace: nil, labels: nil)
    read(path(kind, namespace), labels ? { labelSelector: labels } : {})["items"] || []
  end

  def path(kind, namespace = nil, name = nil)
    base, plural = PATHS.fetch(kind.to_s.downcase.to_sym)
    [base, *(["namespaces", namespace] if namespace), plural, *name].map { |part| part.start_with?("/") ? part : ERB::Util.url_encode(part) }.join("/")
  end

  def read(path, params = {})
    token = ENV.fetch("KUBERNETES_TOKEN_FILE", ACCOUNT.join("token").to_s)
    authority = ENV.fetch("KUBERNETES_CA_FILE", ACCOUNT.join("ca.crt").to_s)
    HttpJson.get(Settings.url(:kubernetes) + path, params:, name: "Kubernetes",
                 token: (File.read(token).strip if File.exist?(token)),
                 ca_file: (authority if File.exist?(authority)))
  end

  def condition(object, type)
    object.dig("status", "conditions")&.find { |condition| condition["type"] == type }
  end

  def true?(object, type) = condition(object, type)&.fetch("status", nil) == "True"
end
