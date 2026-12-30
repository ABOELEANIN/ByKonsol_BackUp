#!/usr/bin/env bash
# Lets the backup workflows of this repository store files in Google Drive, without any key or password.
# Run it once in Google Cloud Shell (https://shell.cloud.google.com), signed in as the owner of the Google Workspace.
# It can be run again: what exists is kept. It costs nothing and needs no billing account.
#
# What it makes: a project "MyLogistics backups", an account for the backup, and the rule that only the workflows on the branch main
# of this one repository may use that account. The account sees nothing in Google Drive until it is added to a shared drive.
set -euo pipefail
REPO_ID=1506919631 # ABOELEANIN/ByKonsol_BackUp: the number stays, a name can be taken by somebody else
NAME='MyLogistics backups'
say() { printf '\n%s\n' "$*"; }
again() { local n; for n in 1 2 3 4 5 6; do "$@" && return 0; sleep 10; done; return 1; } # a new account needs a moment to be known

command -v gcloud > /dev/null || { echo 'Run this in Google Cloud Shell: https://shell.cloud.google.com'; exit 1; }
say "Signed in as $(gcloud config get-value account 2> /dev/null)"

P=$(gcloud projects list --filter="name='$NAME' AND lifecycleState=ACTIVE" --format='value(projectId)' --limit=1)
if [ -z "$P" ]; then
  P="mylogistics-backups-$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')"
  gcloud projects create "$P" --name="$NAME" --quiet
fi
NUMBER=$(gcloud projects describe "$P" --format='value(projectNumber)')
say "1 of 3: project $P. Switching on what it needs (about a minute)"
gcloud services enable drive.googleapis.com iam.googleapis.com iamcredentials.googleapis.com sts.googleapis.com --project "$P" --quiet

say '2 of 3: the account for the backup'
A="backup@$P.iam.gserviceaccount.com"
gcloud iam service-accounts describe "$A" --project "$P" > /dev/null 2>&1 \
  || again gcloud iam service-accounts create backup --display-name='MyLogistics backup' --project "$P" --quiet

say '3 of 3: only the workflows of the backup repository may use it'
gcloud iam workload-identity-pools describe github --location=global --project "$P" > /dev/null 2>&1 \
  || again gcloud iam workload-identity-pools create github --location=global --display-name=GitHub --project "$P" --quiet
gcloud iam workload-identity-pools providers describe backup --workload-identity-pool=github --location=global --project "$P" > /dev/null 2>&1 \
  || again gcloud iam workload-identity-pools providers create-oidc backup --workload-identity-pool=github --location=global --project "$P" --quiet \
    --issuer-uri='https://token.actions.githubusercontent.com' \
    --attribute-mapping='google.subject=assertion.repository_id,attribute.repository_id=assertion.repository_id' \
    --attribute-condition="assertion.repository_id == '$REPO_ID' && assertion.ref == 'refs/heads/main' && assertion.event_name in ['schedule', 'workflow_dispatch']"
again gcloud iam service-accounts add-iam-policy-binding "$A" --project "$P" --quiet --role=roles/iam.workloadIdentityUser \
  --member="principalSet://iam.googleapis.com/projects/$NUMBER/locations/global/workloadIdentityPools/github/attribute.repository_id/$REPO_ID" > /dev/null

cat << T

Done. There is nothing secret in the lines below.

ACCOUNT   $A
PROVIDER  projects/$NUMBER/locations/global/workloadIdentityPools/github/providers/backup
T
