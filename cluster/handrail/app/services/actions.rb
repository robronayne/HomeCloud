# Every button there is. The responses to the alerts show them
module Actions
  module_function

  def all
    [
      ReplaceVpnKey, ReplaceAwsKey, ReplacePhotosKey, NewTailscaleKey, NewPassword, SyncSecret, SyncSecrets,
      SignOutDevice, RemoveDevice, SuspendPerson, RestorePerson,
      TestLockdown, StopNamespace, StartNamespace,
      RestartService, DeployNow,
      Uncordon, Cordon, StartMaintenance, EndMaintenance, SilenceAlert,
      RestartKubernetes, RestartExporter, RestartPi, PowerOffPi,
      CheckDisk, CleanImages, RepairFiles, RescueData, DeleteRescue, UnmountSsd, MountSsd,
      BackUpPasswords, BackUpMachine, TestRestore, StartPatching, UndoKubernetesUpdate,
      RestartContainer, UpdateVm, PatchVm
    ]
  end

  def groups = all.excluding(SilenceAlert).group_by(&:group)

  def find(key) = all.find { |action| action.key == key.to_s }
  def find!(key) = find(key) || raise(Base::Invalid, "There is no button #{key.to_s.truncate(40).inspect}")
end
