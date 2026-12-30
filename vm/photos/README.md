# Immich Photo Backup - Local Primary + Cold Storage

Run [Immich](https://immich.app/) in the [WSL VM](../README.md), with the media drive as primary storage and AWS Glacier Deep Archive for daily disaster recovery backups.

**Cost: ~$0.20/month per 100GB**

## Architecture

```
┌─────────────────────────────────────────────────────────────┐
│  WSL VM on the PC (always on)                               │
│                                                             │
│  ┌────────────────────────────────────────────────────┐     │
│  │  Docker Compose                                    │     │
│  │  ┌──────────┬────────────┬────────┐                │     │
│  │  │ Immich   │ PostgreSQL │ Redis  │                │     │
│  │  │ Server   │ (metadata) │ (cache)│                │     │
│  │  │ :2283    │            │        │                │     │
│  │  └──────────┴────────────┴────────┘                │     │
│  │                                                    │     │
│  │  S3 Sync (daily cold storage backup)               │     │
│  └────────────────────────────────────────────────────┘     │
│                                                             │
│  MEDIA DRIVE (PRIMARY STORAGE)                              │
│  └── /mnt/media/immich/upload  ← All photos                 │
└──────────────────────────┬──────────────────────────────────┘
                           │
                           │ Daily backup (every 24 hours)
                           ▼
    ┌──────────────────────────────────────────────────────────┐
    │                   AWS COLD STORAGE                       │
    │                                                          │
    │   Cold Storage 1              Cold Storage 2             │
    │   (us-west-1)                 (us-west-2)                │
    │   ┌─────────────────┐        ┌─────────────────┐         │
    │   │ Glacier Deep    │        │ Glacier Deep    │         │
    │   │ Archive         │        │ Archive         │         │
    │   │ $0.00099/GB/mo  │        │ $0.00099/GB/mo  │         │
    │   └─────────────────┘        └─────────────────┘         │
    │                                                          │
    │   Both buckets synced daily from local                   │
    └──────────────────────────────────────────────────────────┘
```

### Upload & Sync Flow

```
┌──────────────────────────────────────────────────────────────────────┐
│                        UPLOAD & SYNC FLOW                            │
└──────────────────────────────────────────────────────────────────────┘

  📱 Phone                🖥️  Your Computer              ☁️  AWS Cloud
  ─────                   ─────────────────              ──────────────

    │                           │                              │
    │  1. Upload photos         │                              │
    │  via Immich app           │                              │
    ├──────────────────────────▶│                              │
    │                           │                              │
    │                      ┌────▼─────┐                        │
    │                      │  Immich  │                        │
    │                      │  Server  │                        │
    │                      └────┬─────┘                        │
    │                           │                              │
    │                      ┌────▼─────────┐                    │
    │                      │ Media drive  │                    │
    │                      │ (D:)         │                    │
    │                      └────┬─────────┘                    │
    │                           │                              │
    │                           │  2. Daily backup             │
    │                      ┌────▼─────┐                        │
    │                      │ s3-sync  │                        │
    │                      │container │                        │
    │                      └────┬─────┘                        │
    │                           │                              │
    │                           │  aws s3 sync (DEEP_ARCHIVE)  │
    │                           ├─────────────────────────────▶│
    │                           │                         ┌────▼────────┐
    │                           │                         │Cold Storage │
    │                           │                         │  Bucket 1   │
    │                           │                         │ (us-west-1) │
    │                           │                         │Deep Archive │
    │                           │                         └─────────────┘
    │                           │                              │
    │                           ├─────────────────────────────▶│
    │                           │                         ┌────▼────────┐
    │                           │                         │Cold Storage │
    │                           │                         │  Bucket 2   │
    │                           │                         │ (us-west-2) │
    │                           │                         │Deep Archive │
    │                           │                         └─────────────┘

┌──────────────────────────────────────────────────────────────────────┐
│  KEY POINTS:                                                         │
│  • Photos on the media drive, database on the VM's own disk          │
│  • Daily backup to Glacier Deep Archive (2 regions)                  │
│  • Max data loss: 24 hours (time between daily backups)              │
│  • Restore time: 12-48 hours (Glacier retrieval)                     │
└──────────────────────────────────────────────────────────────────────┘
```

### Cost Breakdown

| Component | Cost/Month |
|-----------|------------|
| Local storage (100GB) | $0.00 |
| Glacier Deep Archive (100GB x 2 regions) | $0.20 |
| **Total** | **~$0.20** |

---

## Quick Start

### Prerequisites

```bash
# macOS
brew install awscli terraform

# Windows
winget install Amazon.AWSCLI
winget install HashiCorp.Terraform

# Configure AWS
aws configure
```

### Step 1: Deploy AWS Infrastructure

```bash
# macOS/Linux                          # Windows (PowerShell)
cd vm/photos/terraform                 cd vm\photos\terraform
cp terraform.tfvars.example terraform.tfvars
terraform init
terraform apply                        # Type 'yes' to confirm
```

Save the output - you'll need it for Step 2. The same folder also makes the buckets of the [Vaultwarden backup](../../cluster/helm/vaultwarden/README.md#setting-up-the-backups). To replace the keys later, see the [runbook](../../runbooks/aws-keys.md).

### Step 2: Fill in the Secrets

```bash
# macOS/Linux                          # Windows (PowerShell)
cd ../docker                           cd ..\docker
cp .env.example .env                   copy .env.example .env
```

Edit `.env` and fill in:
```bash
DB_PASSWORD=<generate with: openssl rand -base64 32>
AWS_ACCESS_KEY_ID=<from terraform output>
AWS_SECRET_ACCESS_KEY=<from: terraform output -raw aws_secret_access_key>
AWS_REGION_1=<from terraform output region_1>
S3_BUCKET_1=<from terraform output s3_cold_storage_1>
AWS_REGION_2=<from terraform output region_2>
S3_BUCKET_2=<from terraform output s3_cold_storage_2>
```

### Step 3: Start Immich

Deploy it with the rest of the VM: see [Building the VM](../README.md#building-the-vm). Ansible copies the `.env` from step 2 to the VM the first time. After that the copy on the VM is the one that counts: edit it there, in `/opt/homecloud/stacks/photos/.env`.

Open http://localhost:2283 and create your admin account.

---

## Essential Commands

Run these in the VM, in `/opt/homecloud/stacks/photos`. To get there, use `wsl -d homecloud-vm` on the PC, or `ssh homecloud@vm` from [another computer](../README.md#managing-the-vm-from-another-computer).

| Action | Command |
|--------|---------|
| **Start** | `docker compose up -d` |
| **Stop** | `docker compose down` |
| **View logs** | `docker compose logs -f` |
| **Restart** | `docker compose restart` |
| **Force backup now** | `docker compose restart db-backup s3-sync` |
| **Check status** | `docker compose ps` |

---

## Mobile App Setup

1. Install **Tailscale** on the phone and sign in
2. Install the **Immich** app
3. Server URL: `http://immich.homecloud.internal`
4. Sign in and turn on auto-backup

---

## Watching the Backups

The database dump and the upload to each region report how they went to [the cluster](../README.md#monitoring):

- **On your phone**: an alert when one fails, or when 36 hours pass without a full backup. The second also covers a PC that is off
- **In Grafana**: **VM - Health** shows the last result, time and size of each, and their logs

A failed dump never replaces the last good one. **Older dumps in Glacier can be empty**: before 2026-12-29, a failed dump was uploaded as a file of 0 bytes. Check the size before restoring one.

---

## Disaster Recovery

### If the Drive Fails

**Step 1: Initiate Glacier Restore (via AWS Console - easier)**
1. Go to S3 Console → Your bucket
2. Select all files in `upload/` folder
3. Actions → Initiate Restore → Choose "Bulk" (12-48 hrs, cheapest)

**Step 2: Download After Restore Completes**
```bash
# In the VM. The aws command is not installed there by default: sudo snap install aws-cli --classic
aws s3 sync s3://YOUR_BUCKET/upload /mnt/media/immich/upload
```

**Step 3: Restart Immich**
```bash
docker compose up -d
```

### Restoring the Database

A dump needs a database image with the same search extension it was made with. The one in `docker-compose.yml` has both: VectorChord, and pgvecto.rs, which Immich used before. So it restores older and newer dumps.

### Restore Costs

| Tier | Time | Cost (100GB) |
|------|------|--------------|
| **Bulk** | 12-48 hrs | ~$0.25 |
| **Standard** | 3-5 hrs | ~$2.00 |

---

## Upgrading Immich

Immich [updates itself](../README.md#updates), except to a new major version. **The phone app and the server must be at most one major version apart**, or the app cannot log in. The app updates itself, so when Immich releases a new major version, read its [migration guide](https://immich.app/blog/) and raise `range` for `immich` in [`vm-images.yaml`](../../cluster/flux/images/vm-images.yaml). Save a copy of the database first, with step 3 [here](../README.md#locked-versions): Immich cannot go back to an older version without it.

Its database is [locked](../README.md#locked-versions), and only changes by hand. **Never go below 1.133.0**: older versions cannot use a database that has moved to VectorChord.

---

## Troubleshooting

```bash
# Check logs for errors
docker compose logs -f immich-server
docker compose logs -f s3-sync

# Verify backup integrity
aws s3 ls s3://YOUR_BUCKET/upload/ --recursive --summarize
```

---

## Cleanup

```bash
# Stop Immich (keep data)
docker compose down

# Delete AWS resources (WARNING: deletes all cloud backups, of the photos, documents AND passwords!)
cd ../terraform && terraform destroy
```

---

## Resources

- [Immich Documentation](https://immich.app/docs)
- [AWS S3 Pricing](https://aws.amazon.com/s3/pricing/)
- [Tailscale](https://tailscale.com/) - Remote access
