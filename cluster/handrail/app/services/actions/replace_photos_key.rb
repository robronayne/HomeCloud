module Actions
  class ReplacePhotosKey < Base
    group "Keys"
    title "Replace the AWS key for photos and documents"
    about "Sends the credentials to the VM over SSH."
    param :id, "Access key ID", /\AAKIA[A-Z0-9]{16}\z/, hint: "Starts with AKIA"
    param :secret, "Secret access key", /\A[A-Za-z0-9\/+]{40}\z/, secret: true, hint: "40 characters. AWS shows it once"

    step "Install the key on the VM" do
      on_machine "vm", "set-photos-key", stdin: "#{params[:id]}\n#{secret(:secret)}\n", timeout: 300
    end

    step "Check the backup log" do
      sleep(20) unless dry
      answer = on_machine("vm", "container-logs immich_s3_sync")
      stop!("AWS rejected the new credentials. Check the key and IAM permissions.") if answer.match?(/InvalidAccessKeyId|SignatureDoesNotMatch|AccessDenied/)
      conclude "Both backup services received the new key. Verify both backups before revoking the previous key."
    end
  end
end
