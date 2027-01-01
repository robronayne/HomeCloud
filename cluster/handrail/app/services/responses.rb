# What to do about each alert. "all" is in the order of the page
module Responses
  module_function

  def all
    [
      PiDown, KubernetesDown, PiHot, PiPaused, DriveMissing, DiskFailing, FilesDamaged,
      VpnLeak, FailedLogins, SuspiciousActivity, KeyRotation, CertificateNotRenewed,
      BackupFailed, RestoreTestFailed, PatchingFailed, VmUpdateFailed,
      SpaceLow, VolumeFull, LogsTrouble, ServiceDown, SetupIncomplete, HeartbeatLost, HandrailTrouble
    ]
  end

  def for(alert) = alert && all.find { |response| response.alerts.include?(alert.name) }&.new(alert)
  def find(key) = all.find { |response| response.key == key.to_s }
end
