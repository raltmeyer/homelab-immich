pipeline {
    agent { label 'jenkins-agent' }

    options {
        disableConcurrentBuilds()
        timeout(time: 20, unit: 'MINUTES')
    }

    parameters {
        booleanParam(
            name: 'SYNC_SECRETS',
            defaultValue: true,
            description: 'Render /opt/immich/.env from HashiCorp Vault (secret/app_immich_production)'
        )
        booleanParam(
            name: 'DEPLOY_IMMICH_VM',
            defaultValue: true,
            description: 'Sync Docker Compose, versions.env, and Nginx config to immich VM (10.10.1.52) and run up -d'
        )
        booleanParam(
            name: 'PULL_IMAGES',
            defaultValue: false,
            description: 'Force docker compose pull before recreating containers on immich VM'
        )
        booleanParam(
            name: 'DEPLOY_MACMINI_ML',
            defaultValue: false,
            description: 'NOT RECOMMENDED — run manually directly on Mac mini (no SSH key installed by design): git pull --rebase && bash mac-mini-ml/deploy-ml.sh --local'
        )
        booleanParam(
            name: 'VERIFY_HEALTH',
            defaultValue: true,
            description: 'Run post-deploy verification checks'
        )
    }

    environment {
        VAULT_ADDR   = 'http://vault.altmeyer.local:8200'
        TARGET_VM    = 'immich.altmeyer.local'
        TARGET_DIR   = '/opt/immich'
        MACMINI_HOST = 'macmini.altmeyer.local'
        MACMINI_DIR  = '/Users/raltmeyer/services/immich-ml'
    }

    stages {
        stage('Lint & Validate') {
            steps {
                sh '''#!/usr/bin/env bash
                set -euo pipefail
                bash -n deploy/*.sh mac-mini-ml/*.sh
                if python3 -c "import yaml" 2>/dev/null; then
                    python3 -c 'import yaml; yaml.safe_load(open("deploy/docker-compose.yml")); print("YAML OK (deploy/docker-compose.yml)")'
                else
                    echo "WARN: PyYAML not installed on agent; skipping Python YAML parse check (docker compose config -q will validate on VM)."
                fi
                '''
            }
        }

        stage('Deploy to immich VM') {
            when {
                branch 'production'
                expression { params.SYNC_SECRETS || params.DEPLOY_IMMICH_VM }
            }
            steps {
                script {
                    withVault(vaultSecrets: [
                        [
                            path: 'secret/app_immich_production',
                            engineVersion: 2,
                            secretValues: [
                                [envVar: 'TZ',               vaultKey: 'TZ'],
                                [envVar: 'DB_USERNAME',      vaultKey: 'DB_USERNAME'],
                                [envVar: 'DB_DATABASE_NAME', vaultKey: 'DB_DATABASE_NAME'],
                                [envVar: 'DB_PASSWORD',      vaultKey: 'DB_PASSWORD']
                            ]
                        ],
                        [
                            path: 'secret/secure-files/altmeyer.key',
                            engineVersion: 2,
                            secretValues: [
                                [envVar: 'SSH_PRIVATE_KEY_B64', vaultKey: 'content']
                            ]
                        ],
                        [
                            path: 'secret/ssh-main-credentials',
                            engineVersion: 2,
                            secretValues: [
                                [envVar: 'SSH_USER', vaultKey: 'ssh_username']
                            ]
                        ]
                    ]) {
                        env.SSH_USER = env.SSH_USER ?: 'raltmeyer'

                        sh '''#!/usr/bin/env bash
                        set -euo pipefail
                        umask 077

                        printf '%s' "${SSH_PRIVATE_KEY_B64}" | base64 -d > deploy_key
                        chmod 600 deploy_key

                        SSH_OPTS="-i deploy_key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o ConnectTimeout=10"

                        if [ "${SYNC_SECRETS}" = "true" ]; then
                            echo "==> Validating Vault secrets and rendering ${TARGET_DIR}/.env..."
                            for req in TZ DB_USERNAME DB_DATABASE_NAME DB_PASSWORD; do
                                if [ -z "${!req:-}" ]; then
                                    echo "ERROR: Required Vault secret '${req}' is empty." >&2
                                    exit 1
                                fi
                            done
                            if [[ ! "${DB_PASSWORD}" =~ ^[A-Za-z0-9]+$ ]]; then
                                echo "ERROR: DB_PASSWORD must be alphanumeric (A-Za-z0-9 only)." >&2
                                exit 1
                            fi

                            {
                                printf 'TZ=%s\n' "${TZ}"
                                printf 'UPLOAD_LOCATION=/mnt/immich/data\n'
                                printf 'THUMB_LOCATION=/mnt/immich/cache/thumbs\n'
                                printf 'ENCODED_VIDEO_LOCATION=/mnt/immich/cache/encoded-video\n'
                                printf 'DB_DATA_LOCATION=/opt/immich/pgdata\n'
                                printf 'DB_USERNAME=%s\n' "${DB_USERNAME}"
                                printf 'DB_DATABASE_NAME=%s\n' "${DB_DATABASE_NAME}"
                                printf 'DB_PASSWORD=%s\n' "${DB_PASSWORD}"
                            } > deploy.env
                            chmod 600 deploy.env

                            scp ${SSH_OPTS} deploy.env "${SSH_USER}@${TARGET_VM}:${TARGET_DIR}/.env"
                            ssh ${SSH_OPTS} "${SSH_USER}@${TARGET_VM}" "chmod 600 '${TARGET_DIR}/.env'"
                        fi

                        if [ "${DEPLOY_IMMICH_VM}" = "true" ]; then
                            echo "==> Syncing Compose, versions.env, and Nginx config to ${TARGET_VM}:${TARGET_DIR}..."
                            scp ${SSH_OPTS} \
                                deploy/docker-compose.yml \
                                deploy/versions.env \
                                deploy/.env.example \
                                "${SSH_USER}@${TARGET_VM}:${TARGET_DIR}/"

                            tar -C deploy/config -cf - . | ssh ${SSH_OPTS} "${SSH_USER}@${TARGET_VM}" \
                                "mkdir -p '${TARGET_DIR}/config' && tar -C '${TARGET_DIR}/config' -xf -"

                            ssh ${SSH_OPTS} "${SSH_USER}@${TARGET_VM}" bash -s -- "${TARGET_DIR}" "${PULL_IMAGES}" <<'REMOTE_EOF'
set -euo pipefail
TARGET_DIR="$1"
PULL_IMAGES="$2"

if [ ! -f "${TARGET_DIR}/.env" ]; then
    echo "ERROR: ${TARGET_DIR}/.env not found." >&2
    exit 1
fi
if [ ! -f "${TARGET_DIR}/ssl/server.crt" ] || [ ! -f "${TARGET_DIR}/ssl/server.key" ]; then
    echo "ERROR: Missing TLS certificate/key in ${TARGET_DIR}/ssl/. Deploy wildcard cert from homelab-ui (/options/certificates) or run 'make sync-certs'." >&2
    exit 1
fi
if ! mountpoint -q /opt/immich/pgdata; then
    echo "ERROR: /opt/immich/pgdata is not mounted!" >&2
    exit 1
fi
for sentinel in /mnt/immich/data/.immich /mnt/immich/cache/thumbs/.immich /mnt/immich/cache/encoded-video/.immich; do
    if [ ! -f "${sentinel}" ]; then
        echo "ERROR: Missing Immich NFS sentinel '${sentinel}'." >&2
        exit 1
    fi
done

cd "${TARGET_DIR}"
docker compose --env-file versions.env --env-file .env -f docker-compose.yml config -q
if [ "${PULL_IMAGES}" = "true" ]; then
    docker compose --env-file versions.env --env-file .env -f docker-compose.yml pull
fi
docker compose --env-file versions.env --env-file .env -f docker-compose.yml up -d --remove-orphans
docker compose --env-file versions.env --env-file .env -f docker-compose.yml ps
REMOTE_EOF
                        fi
                        '''
                    }
                }
            }
            post {
                always {
                    sh 'rm -f deploy_key deploy.env'
                }
            }
        }

        stage('Deploy ML to Mac mini') {
            when {
                branch 'production'
                expression { params.DEPLOY_MACMINI_ML }
            }
            steps {
                script {
                    withVault(vaultSecrets: [
                        [
                            path: 'secret/secure-files/altmeyer.key',
                            engineVersion: 2,
                            secretValues: [
                                [envVar: 'SSH_PRIVATE_KEY_B64', vaultKey: 'content']
                            ]
                        ],
                        [
                            path: 'secret/ssh-main-credentials',
                            engineVersion: 2,
                            secretValues: [
                                [envVar: 'SSH_USER', vaultKey: 'ssh_username']
                            ]
                        ]
                    ]) {
                        env.SSH_USER = env.SSH_USER ?: 'raltmeyer'

                        sh '''#!/usr/bin/env bash
                        set -euo pipefail
                        umask 077

                        printf '%s' "${SSH_PRIVATE_KEY_B64}" | base64 -d > deploy_key
                        chmod 600 deploy_key

                        # shellcheck disable=SC1091
                        source deploy/versions.env
                        echo "==> Deploying immich-machine-learning (${IMMICH_VERSION}) to ${MACMINI_HOST}..."

                        SSH_OPTS="-i deploy_key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o ConnectTimeout=10"

                        ssh ${SSH_OPTS} "${SSH_USER}@${MACMINI_HOST}" "mkdir -p '${MACMINI_DIR}/bundle'"
                        tar -C mac-mini-ml -cf - deploy-ml.sh run-immich-ml.sh verify-ml.sh com.altmeyer.immich-ml.plist.tmpl | \
                            ssh ${SSH_OPTS} "${SSH_USER}@${MACMINI_HOST}" "tar -C '${MACMINI_DIR}/bundle' -xf -"
                        scp ${SSH_OPTS} deploy/versions.env "${SSH_USER}@${MACMINI_HOST}:${MACMINI_DIR}/bundle/versions.env"

                        ssh ${SSH_OPTS} "${SSH_USER}@${MACMINI_HOST}" \
                            "bash '${MACMINI_DIR}/bundle/deploy-ml.sh' --local --version '${IMMICH_VERSION}'"
                        '''
                    }
                }
            }
            post {
                always {
                    sh 'rm -f deploy_key'
                }
            }
        }

        stage('Verify Health') {
            when {
                branch 'production'
                expression { params.VERIFY_HEALTH }
            }
            steps {
                script {
                    withVault(vaultSecrets: [
                        [
                            path: 'secret/secure-files/altmeyer.key',
                            engineVersion: 2,
                            secretValues: [
                                [envVar: 'SSH_PRIVATE_KEY_B64', vaultKey: 'content']
                            ]
                        ],
                        [
                            path: 'secret/ssh-main-credentials',
                            engineVersion: 2,
                            secretValues: [
                                [envVar: 'SSH_USER', vaultKey: 'ssh_username']
                            ]
                        ]
                    ]) {
                        env.SSH_USER = env.SSH_USER ?: 'raltmeyer'

                        sh '''#!/usr/bin/env bash
                        set -euo pipefail
                        umask 077

                        printf '%s' "${SSH_PRIVATE_KEY_B64}" | base64 -d > deploy_key
                        chmod 600 deploy_key

                        SSH_OPTS="-i deploy_key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o ConnectTimeout=10"

                        sleep 5
                        if [ "${DEPLOY_IMMICH_VM}" = "true" ] || [ "${SYNC_SECRETS}" = "true" ]; then
                            ssh ${SSH_OPTS} "${SSH_USER}@${TARGET_VM}" \
                                "bash -s -- --remote-dir '${TARGET_DIR}'" < deploy/verify-vm.sh
                        fi
                        if [ "${DEPLOY_MACMINI_ML}" = "true" ]; then
                            ssh ${SSH_OPTS} "${SSH_USER}@${MACMINI_HOST}" \
                                "bash -s -- --local --wait 20" < mac-mini-ml/verify-ml.sh
                        fi
                        '''
                    }
                }
            }
            post {
                always {
                    sh 'rm -f deploy_key'
                }
            }
        }
    }

    post {
        always {
            cleanWs()
        }
    }
}
