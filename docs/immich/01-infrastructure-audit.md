# 01 — Auditoria da Infraestrutura Atual do Homelab

Levantamento técnico consolidado a partir da documentação viva em [`homelab/systems/`](file:///Users/raltmeyer/dev/raltmeyer/homelab/systems/README.md) e da arquitetura atual do [`homelab-voice-hub`](../architecture.md), identificando recursos disponíveis, restrições operacionais (especialmente **Eco-Mode**) e pontos de integração para a stack do **Immich**.

---

## 1. Cluster Proxmox VE 9.2 & Política de Energia (Eco-Mode)

O cluster `altmeyer.local` possui **5 nós Proxmox VE 9.2** com quorum ponderado Corosync (`7` votos totais, limiar `4`, âncora `jupiter=4`) e uma política de **Eco-Mode** nos fins de semana que impacta diretamente onde serviços 24/7 devem rodar:

| Nó Proxmox | IP | Votos | Hardware (CPU / RAM / NIC) | GPU | Tier / Energia | Papel Atual |
| :--- | :---: | :---: | :--- | :--- | :--- | :--- |
| **`jupiter`** | `10.10.1.19` | **4** | Xeon E5-2673 v4 (20C/40T), **94 GiB ECC**, 2.5GbE | BMC | **Tier 0 (24/7)** | `truenas` (VM 204), `haos` (VM 301), `observability` (VM 103), `AD` (VM 201), `milkyway` (VM 203), CI/CD (`harbor`, `jenkins`), `k8s-production-worker-1` (VM 582) |
| **`risa`** | `10.10.1.10` | **1** | Xeon E5-2673 v4 (20C/40T), **94 GiB ECC**, 2.5GbE | BMC | **Tier 0 (24/7)** | DBs Core (`postgresql` 208, `mssql` 209, `mysql` 210 em ZFS RAID10), `app-senior` (620), `vault` (1006), `web-gateway` (806), `k8s-production-master-1` (581) |
| **`saturn`** | `10.10.1.11` | **1** | Xeon E5-2673 v4 (20C/40T), **62 GiB ECC**, 2.5GbE | BMC | **Tier 2 (Eco-Mode — OFF fins de semana)** | `pbs-master` (205), `echo-hub` (302), `tailscale-gateway` (199), `n8n` (101), `awx` (1010) |
| **`mars`** | `10.10.1.12` | **1** | Xeon E5-2673 v4 (20C/40T), **62 GiB ECC**, 2.5GbE | **NVIDIA GTX 1070 Ti (8 GB)** | **Tier 2 (Eco-Mode — OFF fins de semana)** | `LLM-GPU` (820, PCIe passthrough GTX 1070 Ti), `v-station1..6`, `pbs-secondary` (207), `rancher` (1011) |
| **`vulcan`** | `10.10.1.13` | **0** | Dual Xeon E5-2450 (16C/32T), **94 GiB ECC**, 4× 1GbE | Matrox | **Tier 1 (Standby/Swing)** | Sandbox Senior (`vmbr1`), K8s `dev`/`sandbox` (dormentes), manutenção/DR |

### Achados Críticos de Compute & Armazenamento Local (Tier 0)

1. **`jupiter` (94 GiB RAM, 20C/40T) — Candidato Natural**:
   - VMs ativas somam ~60–65 GiB alocados (`truenas` 16G, `milkyway` 10G, `k8s-prod-worker` 9G, `observability` 8G, `auva` 8G, `haos` 8G, `vida-nas` legado 8G em descomissionamento, `jenkins` 4G, `jenkins-agent` 4G, `harbor` 2G, `AD` 2G, `denebola` 1.5G) — há **folga confortável de CPU e RAM** (especialmente após descomissionar `vida-nas` VM `601`).
   - Pools SSD/NVMe disponíveis no `jupiter`:
     - `jupiter-S10NV-zfss` (500 GB NVMe): `AD`, `auva`, `truenas` OS, `haos`
     - `jupiter-S11NV-zfss` (500 GB NVMe): `harbor`, `jenkins`, `jenkins-agent` (total ~90 GB alocados → **~350+ GB livres!**)
     - `jupiter-S21SS-zfss` (240 GB SATA SSD): `milkyway`, `denebola`
     - `jupiter-S22SS-zfss` (240 GB SATA SSD): `k8s-production-worker-1` (`30G` → **~180+ GB livres!**)
     - `jupiter-S23SS-lvmthin` (240 GB SATA SSD, anti-churn): `observability`, `vida-nas` (601)
   - **Vantagem de localidade:** `truenas` (VM `204`) roda no `jupiter`. Uma VM do Immich no `jupiter` acessa NFS no TrueNAS via `vmbr0` em memória/kernel intra-host, sem consumir banda física do switch 2.5GbE.

2. **`risa` (94 GiB RAM, 20C/40T) — Alternativa Tier 0**:
   - Hospeda DBs críticos (`mssql` 12G, `postgresql` 2G, `mysql` 2G), `app-senior` (16G), `k8s-prod-master` (6G), `vault` (2G), `web-gateway` (2G), `web-server` (2G), `vida-ad` (2G) — soma ~46 GiB alocados (~48 GiB livres).
   - Possui `risa-R20SS-zfs10-db` (4× 240 GB SATA RAID10 `sync=always`) e 2× 500 GB NVMe (`risa-S10NV-zfss`, `risa-S11NV-zfss`).
   - Porém, como `risa` é dedicada a DBs/ERP e o NAS está no `jupiter`, colocar o Immich no `risa` faria todo o tráfego de mídia/thumbs atravessar a rede física entre `risa` e `jupiter`.

3. **Padrão de Discos Proxmox (`pve-VMs-disk-summary.md`)**:
   - Todas as VMs Linux seguem: controlador `virtio-scsi-single`, `cpu=x86-64-v2-AES`, `aio=io_uring`, `ssd=1`, `iothread=1`, `discard=on`, `cache=writeback` para OS e `cache=none` (`O_DIRECT`) para discos de banco de dados ACID, com limites de banda/IOPS configurados para longevidade dos SSDs.

---

## 2. NAS & Armazenamento (`altmeyer-nas` — TrueNAS SCALE)

- **Host**: `nas-altmeyer.altmeyer.local` (`10.10.1.54`), VM `204` no **`jupiter`** (Tier 0, 24/7).
- **Hardware**: 4× 3 TB WD Purple HDDs em passthrough direto → pool ZFS **`altmeyer_data`** (RAIDZ1).
- **Capacidade auditada**:
  - Bruto: `10.9 TB` | Útil: `~7.8 TB` | Usado: `2.14 TB` (`27%`) | **Disponível: `5.66 TB`**.
- **Datasets existentes relevantes (Tier 1 Pessoal)**:
  - `altmeyer_data/users_rogerio`: **`843 GB`**
  - `altmeyer_data/vcontainers`: `199 GB`
  - `altmeyer_data/users_celita`: **`14.6 GB`**
  - `altmeyer_data/public`: `7.88 GB`
  - `altmeyer_data/truenas-config`: `<1 MB`
- **Serviços ativos no NAS**: SMB/CIFS, NFS, iSCSI (via Democratic-CSI para K8s), S3 (Loki), Prometheus Exporter (`:9108`).

> [!IMPORTANT]
> Os datasets `users_rogerio` (`843 GB`) e `users_celita` (`14.6 GB`) já existem como Tier 1 replicados para o `pbs-master` e sincronizados com o Google One 5 TB. O plano de armazenamento do Immich (ver [03-storage-and-backup-plan.md](03-storage-and-backup-plan.md)) deve evitar duplicação desnecessária desses acervos.

---

## 3. Kubernetes (K3s) & GitOps

- **3 clusters K3s** com datastore PostgreSQL remoto (`10.10.1.22` na `risa`), **FluxCD** (`homelab-k8s-gitops`), **External Secrets Operator (ESO)** integrado ao Vault e **Democratic-CSI** (`truenas-nfs` RWX e `truenas-iscsi` RWO).
- **Cluster `production`** (Always Online, Ingress VIP `10.10.3.81`):
  - `k8s-production-master-1` (VM `581` na `risa`): 3 vCPU, 6 GB RAM.
  - `k8s-production-worker-1` (VM `582` no `jupiter`): **6 vCPU, 9 GB RAM** *(único worker de produção!)*.
- **Restrição importante**: Como `production` possui apenas **1 worker com 9 GB RAM** compartilhado por todas as aplicações K8s (`homelab-ui`, ingress, ESO, Flux, Democratic-CSI), rodar Immich (Server + ML + Postgres VectorChord + Valkey, que demandam ~4–8 GB RAM em pico) no K3s exigiria expandir a VM `582` para pelo menos 16–20 GB RAM e aumentaria a complexidade operacional em upgrades do Immich.

---

## 4. Rede, DNS, Acesso Remoto & Segurança

- **LAN Core**: `10.10.0.0/20` (Gateway MikroTik RB3011 `10.10.1.1`, Dual-WAN Fiber + Claro).
- **DNS-as-Code**: `homelab-dns-updater` (`dns_records.yaml` + Terraform via Jenkins) gerencia registros autoritativos no MikroTik + Active Directory (`altmeyer.local` e `*.lab.altmeyer.com.br`).
- **Acesso Remoto (Stealth — Zero portas TCP expostas)**:
  - **Tailscale Gateway** (`VM 199`, `10.10.1.99`, `UDP :41641`) anuncia `10.10.0.0/20` + Exit Node com TCP MSS clamping (`1240`) para iPhone, Fold 7 e Macs em viagem.
  - **Atenção Eco-Mode**: `VM 199` (`tailscale-gateway`) atualmente roda no **`saturn`** (`Tier 2`). Se `saturn` desligar no fim de semana, o acesso remoto dos celulares via Tailscale depende de outro subnet router (ex.: `rogerios-mac-mini` se configurado) ou da migração futura da VM `199` para `jupiter`/`risa` (Tier 0).
- **Segredos (`Zero Hardcoded Secrets`)**:
  - Fluxo obrigatório: `~/.mysecrets/my_secrets.sh` → `homelab-secrets-provisioner` (`libraries.yaml`) → **HashiCorp Vault** (`10.10.1.47:8200`, VM `1006` na `risa`).
- **Observabilidade**:
  - `observability.altmeyer.local` (`10.10.1.21`, VM `103` no `jupiter`): Prometheus (`:9090`), Alertmanager (`:9093` → Telegram + PagerDuty), Loki (`:3100`), Grafana (`:3000`) e portal `homelab-ui`.

---

## 5. Estratégia de Backups 3-2-1 Existente

- **Tier 1 (`pbs-master`, `10.10.1.58`, VM `205` no `saturn`)**:
  - Backups diários de VMs PVE (`02:00`, retenção `7d/4w/12m/1y`).
  - Réplica ZFS PUSH dos datasets Tier 1 do `altmeyer-nas` (Terça & Quinta `23:30`, 8 semanas, `readonly=on`).
  - Espaço livre estimado no `backup-pool` (4× 2 TB RAIDZ1): **`~2.24 TB` livres** (~56% usado após réplica Tier 1 atual).
- **Tier 2 (`pbs-secondary`, `10.10.1.59`, VM `207` no `mars`)**: pull automático de VMs PBS.
- **Tier 3 (Offsite — Google One 5 TB)**:
  - `truenas` envia datasets Tier 1 via **Cloud Sync Tasks nativas (`rclone crypt`)** aos **domingos (`02:00`–`02:40`)** — funciona 24/7 pois `jupiter` é Tier 0.
  - Limite de upload diário do Google Drive: `700 GB/dia` (já tratado com `--max-transfer=700G`).

---

## 6. Nó de IA Dedicado para Fotos (`rogerios-mac-mini`)

Conforme documentado em [`homelab/systems/proxmox/runbooks/corosync-qdevice.md`](file:///Users/raltmeyer/dev/raltmeyer/homelab/systems/proxmox/runbooks/corosync-qdevice.md) e [`homelab/systems/workstations/README.md`](file:///Users/raltmeyer/dev/raltmeyer/homelab/systems/workstations/README.md):

- **Host**: `rogerios-mac-mini` (Apple Silicon, macOS, IP LAN dedicado / Tailscale peer com key expiry disabled).
- **Decisão prévia já alinhada no homelab (Dez/2026)**: o antigo `corosync-qdevice` (Multipass VM `pve-qdevice`) foi **aposentado especificamente para liberar RAM no Mac mini para cargas de IA de processamento de fotos**.
- **Papel nesta arquitetura**: executar o serviço **`immich-machine-learning` nativamente no macOS** (aceleração **Apple CoreML / Neural Engine / Metal**), assumindo todo o reconhecimento facial (InsightFace), busca semântica/classificação (CLIP) e OCR, deixando:
  - A **VM `303` (`immich` no `jupiter`)** leve e focada em API, banco `VectorChord`, ingestão, thumbnails e streaming.
  - A **GTX 1070 Ti (`mars`, VM `820` `LLM-GPU`)** 100% livre para o Ollama (`qwen3:8b`) do `homelab-voice-hub`, sem disputa de VRAM.

---

## 7. Estado Atual do `homelab-voice-hub` (`echo-hub`)

- **VM `302` (`echo-hub`)**: roda no **`saturn`** (`10.10.1.51/20`), 4 vCPU, 8 GB RAM, 64 GB disco (`saturn-S22SS-zfss`).
- **`echo-photo-proxy` (`:8085`, `services/photo-proxy/app/main.py`)**:
  - Hoje indexa apenas arquivos locais em `/photos` (`/opt/echo-hub/mnt/photos`) com re-scan a cada 60s.
  - Suporta `.jpg`, `.jpeg`, `.png`, `.webp`, `.heic`, `.heif` (`pillow-heif`), aplica `exif_transpose`, smart-crop Lanczos (`ImageOps.fit`) e cache atômico em disco `/cache/<profile>/<photo_id>.<fmt>`.
  - Perfis ativos: `show5` (`960×480` WebP), `show8` (`1280×800` WebP), `cyd28` (`320×240` JPEG baseline), `cyd28_240` (`240×180` JPEG baseline), `cyd35` (`480×320` JPEG baseline), `sq480` (`480×480` JPEG baseline), `tv1080` (`1920×1080` WebP), `tv4k` (`3840×2160` WebP).
  - Contratos consumidos pelas telas: `GET /manifest.json`, `GET /photo/{id}`, `GET /latest`, `GET /health`, `GET /metrics`.
- **Conclusão da auditoria**: O `photo-proxy` já desacopla completamente as telas da fonte de fotos — basta adicionar um provedor `immich` mantendo **100% dos contratos atuais intactos**.
