module Responses
  class CertificateNotRenewed < Base
    title "Certificate renewal overdue"
    alerts "CertificateNotRenewed"
    about "Check certificate readiness, expiry and the cert-manager controller."

    check(:trend) { Checks::Graph.new(%((certmanager_certificate_expiration_timestamp_seconds{name="#{name}",namespace="#{namespace}"} - time()) / 86400), label: "Certificate lifetime remaining", unit: " days", hours: 168, digits: 1) }
    check(:certificate) { Checks::Resource.new(:certificate, name, namespace:, condition: "Ready", label: "Certificate readiness") }
    check(:left) { Checks::Reading.new(%((certmanager_certificate_expiration_timestamp_seconds{name="#{name}"} - time()) / 86400), label: "Time until it expires", unit: " days") }
    check(:manager) { Checks::Rollout.new("cert-manager/cert-manager", label: "Controller deployment for cert-manager") }
    check(:log) { Checks::Log.new(%({namespace="cert-manager"} |~ "(?i)error"), label: "Errors in the cert-manager log, last 24 h", hours: 24) }
    check(:kubectl) { Checks::Kubectl.new(:certificates, label: "Certificates in #{namespace}", namespace:) if valid_namespace? }

    cause(:manager, try: %i[restart_service]) { "The cert-manager deployment is unavailable. Check the controller rollout." if bad?(:manager) }
    cause(:certificate, try: %i[restart_service]) { "The certificate is nearing expiry. Review the certificate status and cert-manager errors." }

    option :restart_service, service: "cert-manager/cert-manager"
    option :deploy_now
  end
end
