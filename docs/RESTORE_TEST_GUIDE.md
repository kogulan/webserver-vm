# Restore Test Guide

This guide tests that a backup can rebuild your server. You do it on a **spare VM**, never on the live server, because the restore replaces data.

Expected time: about 1 hour, most of it waiting for setup.

---

## What you need

- A spare Oracle VM (Ubuntu 24.04), in the same region as the live server.
- A recent backup from the live server: one `files_…tar.gz`, one `postgres_full_…sql.gz`, and one `mariadb_full_…sql.gz`, all with the same timestamp.
- Your SSH access to both servers.

> **Do not point your domain at the spare VM.** Use its IP address only. The test server must never take traffic meant for the live server.

---

## Step 1: Choose a backup on the live server

SSH into the live server and run:

```bash
ls -lt /opt/deploy/backups/ | head -n 10
```

Note the newest `files_…tar.gz` and the two dump files with the same timestamp.

Check that the archive contains secrets. If this prints nothing, pick an older archive made after the secrets change, or wait for the next backup:

```bash
sudo tar -tzf /opt/deploy/backups/files_YYYY-MM-DD_HHMMSS.tar.gz | grep secrets/
```

You should see lines like `./secrets/.env` and `./secrets/automation/.env`.

---

## Step 2: Copy the backup to the spare VM

From your own computer (not from either server), copy the three files. Replace the placeholders with your real values:

```bash
scp ubuntu@LIVE_IP:/opt/deploy/backups/files_TS.tar.gz .
scp ubuntu@LIVE_IP:/opt/deploy/backups/postgres_full_TS.sql.gz .
scp ubuntu@LIVE_IP:/opt/deploy/backups/mariadb_full_TS.sql.gz .
scp files_TS.tar.gz postgres_full_TS.sql.gz mariadb_full_TS.sql.gz ubuntu@SPARE_IP:~/
```

`TS` is the timestamp, for example `2026-12-20_155431`.

> These files contain passwords. Delete them from your computer and the spare VM when the test is finished.

---

## Step 3: Get the scripts onto the spare VM

SSH into the spare VM and run:

```bash
cd ~
git clone https://github.com/kogulan/webserver-vm.git
cd webserver-vm
```

Then copy in the updated files from the zip you were given, so the spare VM runs the same scripts as the live server. Check the restore script is present:

```bash
ls -l scripts/restore.sh
```

---

## Step 4: Restore the files (before setup)

```bash
cd ~/webserver-vm
sudo bash scripts/restore.sh files ~/files_TS.tar.gz
```

When asked, type `RESTORE` and press Enter.

**What you should see:** a line `Restored /opt/deploy/…` for each secret file, then `Files restored. Next: run setup.sh…`

If you see `This archive has no secrets/ folder`, the backup is too old. Go back to Step 1 and choose a newer one.

**Check the secret files:**

```bash
sudo stat -c '%a %n' /opt/deploy/.env /opt/deploy/db/.env /opt/deploy/automation/.env /opt/deploy/webserver/.env /opt/deploy/storage/sftp.json
```

Every line should start with `600`.

---

## Step 5: Run setup

```bash
sudo bash setup.sh
```

Answer the prompts like this. Your restored settings are shown in brackets:

| Prompt | Answer | Why |
|---|---|---|
| `MAIN_DOMAIN … Do you want to change it?` | `n` | Keep the restored value |
| `ADMIN_EMAIL … change it?` | `n` | Keep |
| `ACCESS_CHOICE … change it?` | `n` | Keep (port mode) |
| `SSL_CHOICE … change it?` | **`y`**, then choose **`2`** (self-signed) | Let's Encrypt would fail, because your domain points to the live server |
| `TIMEZONE … change it?` | `n` | Keep |

**What you should see:** the steps run in order, each database and container starts, and the output ends with `Setup Successful!` and `All services are answering`. The final smoke test may report failures, because the certificate is self-signed. That is expected for this test.

Check that the containers are running:

```bash
sudo docker ps --format 'table {{.Names}}\t{{.Status}}'
```

---

## Step 6: Restore the databases (after setup)

```bash
sudo bash scripts/restore.sh databases ~/postgres_full_TS.sql.gz ~/mariadb_full_TS.sql.gz
```

Type `RESTORE` when asked.

**What you should see:** `Stopping app containers…`, `Dropping the application databases…`, `Restoring PostgreSQL…`, `Restoring MariaDB…`, `Starting app containers…`. Some lines such as `ALTER ROLE` or `already exists` are normal. The restore continues past them.

---

## Step 7: Check the restored data

**PostgreSQL has the n8n tables:**

```bash
sudo docker exec postgres-db sh -c 'export PGPASSWORD="$POSTGRES_PASSWORD"; psql -U admin -d n8n -c "\dt"' | head -n 20
```

You should see a list of tables. An empty list means the restore did not work.

**MariaDB has the web database:**

```bash
sudo docker exec mariadb-db sh -c 'export MYSQL_PWD="$MARIADB_ROOT_PASSWORD"; mariadb -u root -e "SHOW DATABASES;"'
```

`web_app_db` should be in the list.

**n8n opens with your workflows:**

In a browser, open `https://SPARE_IP:5678`. Accept the certificate warning. Log in with your usual n8n account.

- Your workflows should be listed, the same as on the live server.
- Open one existing credential and check it loads without an error. This is the strongest check: it proves the **encryption key** was restored correctly, so stored credentials can be read.

**Huginn and Activepieces:** open `https://SPARE_IP:3000` and `https://SPARE_IP:8081` and log in with your usual accounts.

---

## Pass or fail

**The test passes when all of these are true:**

- [ ] Every secret file has mode `600` after the files restore.
- [ ] Setup finishes and every container is running.
- [ ] Both databases list their tables or databases.
- [ ] n8n shows the same workflows, and an existing credential loads.
- [ ] Huginn and Activepieces accept your usual login.

**If something fails:** note the step number and the exact message, and send it to me. Do not repeat the test on the live server.

---

## Clean up

When the test is done:

1. Delete the three backup files from the spare VM and your computer: `rm ~/files_*.tar.gz ~/postgres_full_*.sql.gz ~/mariadb_full_*.sql.gz`
2. Delete the spare VM from the Oracle console, unless you want to keep it for future tests.

---

## Notes

- **Never run `restore.sh databases` on the live server** unless you are rebuilding it. It replaces the current databases.
- Restoring a backup from before a password change brings back the old passwords. Use the newest backup after any rotation.
- Run this test again after every major change to the scripts, and once every few months.
