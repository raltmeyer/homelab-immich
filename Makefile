.PHONY: help lint provision-dry-run provision migrate-jupiter-dry-run migrate-jupiter bootstrap sync-secrets sync-certs deploy deploy-dry-run pull verify ps logs restart ml-deploy ml-deploy-local ml-deploy-dry-run ml-verify ml-verify-local ml-logs ml-restart import-install import-rogerio-dry-run import-rogerio

SHELL := /bin/bash
SERVICE ?=
ROGERIO_TAKEOUT_DIR ?= /Volumes/NVME500Gb/Media/google-photos-raltmeyer

help:
	@echo "homelab-immich targets:"
	@echo "  make lint                       - Syntax-check shell scripts and validate YAML files"
	@echo "  make provision-dry-run          - Print qm clone/config commands (saturn) without executing"
	@echo "  make provision                  - Clone template 9005 -> VM 303 on saturn and start"
	@echo "  make migrate-jupiter-dry-run    - Preview qm migrate 303 saturn -> jupiter (per-disk pools)"
	@echo "  make migrate-jupiter            - Migrate VM 303 from saturn to jupiter (Tier 0, intra-host NAS)"
	@echo "  make bootstrap                  - Configure OS, scsi1 pgdata, Docker, NFSv4 mounts, chrony on 10.10.1.52"
	@echo "  make sync-secrets               - Render /opt/immich/.env on VM from homelab-secrets-provisioner/Vault"
	@echo "  make sync-certs                 - Sync *.lab.altmeyer.com.br wildcard cert from homelab-ui (10.10.1.50)"
	@echo "  make deploy [SERVICE=<name>]    - Sync compose/configs & deploy stack on 10.10.1.52"
	@echo "  make deploy-dry-run [SERVICE=.] - Preview rsync and docker compose actions without changing VM"
	@echo "  make pull                       - Pull pinned images (from deploy/versions.env) & recreate stack"
	@echo "  make verify                     - Run health, mount, API, TLS, and Mac mini ML checks on 10.10.1.52"
	@echo "  make ps                         - Show running containers on VM 10.10.1.52"
	@echo "  make logs SERVICE=<name>        - Tail container logs on VM 10.10.1.52"
	@echo "  make restart SERVICE=<name>     - Restart a single container on VM 10.10.1.52"
	@echo "  make ml-deploy-local            - [Recommended on Mac mini] Install/upgrade CoreML locally (Zero SSH)"
	@echo "  make ml-verify-local            - [Recommended on Mac mini] Verify LaunchAgent, :3003/ping, and CoreML logs"
	@echo "  make ml-deploy                  - Deploy/upgrade native CoreML service via SSH (requires SSH key on Mac mini)"
	@echo "  make ml-deploy-dry-run          - Preview Mac mini CoreML deploy without applying changes"
	@echo "  make ml-verify                  - Verify LaunchAgent, :3003/ping, and CoreML logs via SSH"
	@echo "  make ml-logs                    - Tail Mac mini CoreML logs via SSH"
	@echo "  make ml-restart                 - Restart Mac mini CoreML LaunchAgent via SSH"
	@echo "  make import-install             - Install immich-go (v0.32.0) locally into ~/.local/bin"
	@echo "  make import-rogerio-dry-run     - Dry-run Google Photos Takeout import for rogerio"
	@echo "  make import-rogerio             - Run Google Photos Takeout import for rogerio"

lint:
	bash -n deploy/*.sh mac-mini-ml/*.sh scripts/google-photos-import/*.sh
	python3 -c 'import yaml; files = ["deploy/docker-compose.yml"]; [yaml.safe_load(open(f)) for f in files]; print(f"YAML OK ({len(files)} files)")'

provision-dry-run:
	bash deploy/provision-vm.sh --dry-run

provision:
	bash deploy/provision-vm.sh

migrate-jupiter-dry-run:
	bash deploy/provision-vm.sh --migrate-target --dry-run

migrate-jupiter:
	bash deploy/provision-vm.sh --migrate-target

bootstrap:
	bash deploy/bootstrap-vm.sh --remote

sync-secrets:
	bash deploy/sync-secrets.sh

sync-certs:
	bash deploy/sync-certs.sh

deploy:
	@if [ -n "$(SERVICE)" ]; then \
		bash deploy/deploy.sh --service "$(SERVICE)"; \
	else \
		bash deploy/deploy.sh; \
	fi

deploy-dry-run:
	@if [ -n "$(SERVICE)" ]; then \
		bash deploy/deploy.sh --service "$(SERVICE)" --dry-run; \
	else \
		bash deploy/deploy.sh --dry-run; \
	fi

pull:
	bash deploy/deploy.sh --pull

verify:
	bash deploy/verify-vm.sh --remote

ps:
	@bash -c 'source deploy/lib.sh; load_vm_config deploy; require_local_ssh_keys; ssh_opts_array; ssh "$${SSH_OPTS[@]}" "$${VM_USER}@$${VM_IP}" "cd $${REMOTE_DIR} && docker compose --env-file versions.env --env-file .env ps"'

logs:
	@test -n "$(SERVICE)" || (echo "Usage: make logs SERVICE=<service_name>" >&2; exit 1)
	@bash -c 'source deploy/lib.sh; load_vm_config deploy; require_local_ssh_keys; ssh_opts_array; ssh "$${SSH_OPTS[@]}" "$${VM_USER}@$${VM_IP}" "cd $${REMOTE_DIR} && docker compose --env-file versions.env --env-file .env logs -f --tail=100 $(SERVICE)"'

restart:
	@test -n "$(SERVICE)" || (echo "Usage: make restart SERVICE=<service_name>" >&2; exit 1)
	@bash -c 'source deploy/lib.sh; load_vm_config deploy; require_local_ssh_keys; ssh_opts_array; ssh "$${SSH_OPTS[@]}" "$${VM_USER}@$${VM_IP}" "cd $${REMOTE_DIR} && docker compose --env-file versions.env --env-file .env restart $(SERVICE)"'

ml-deploy-local:
	bash mac-mini-ml/deploy-ml.sh --local

ml-verify-local:
	bash mac-mini-ml/verify-ml.sh --local

ml-deploy:
	bash mac-mini-ml/deploy-ml.sh --remote

ml-deploy-dry-run:
	bash mac-mini-ml/deploy-ml.sh --remote --dry-run

ml-verify:
	bash mac-mini-ml/verify-ml.sh --remote

ml-logs:
	@bash -c 'source deploy/lib.sh; load_vm_config deploy; require_local_ssh_keys; ssh_opts_array; ssh "$${SSH_OPTS[@]}" "$${MACMINI_USER}@$${MACMINI_HOST}" "tail -n 100 -f ~/Library/Logs/immich-ml.out.log ~/Library/Logs/immich-ml.err.log"'

ml-restart:
	@bash -c 'source deploy/lib.sh; load_vm_config deploy; require_local_ssh_keys; ssh_opts_array; ssh "$${SSH_OPTS[@]}" "$${MACMINI_USER}@$${MACMINI_HOST}" "launchctl kickstart -k gui/$$(id -u)/com.altmeyer.immich-ml"'

import-install:
	bash scripts/google-photos-import/install-immich-go.sh

import-rogerio-dry-run:
	bash scripts/google-photos-import/import-google-photos.sh --user rogerio@altmeyer.com.br --source "$(ROGERIO_TAKEOUT_DIR)" --dry-run

import-rogerio:
	bash scripts/google-photos-import/import-google-photos.sh --user rogerio@altmeyer.com.br --source "$(ROGERIO_TAKEOUT_DIR)"
