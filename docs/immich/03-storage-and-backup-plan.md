# 03 — Plano de Armazenamento (TrueNAS ZFS), Banco de Dados & Backups 3-2-1

O sucesso a longo prazo de uma instância do Immich depende de **separar corretamente dados de alta latência/alto volume (mídia)** de **dados sensíveis a latência/locks (PostgreSQL + cache)**, e de alinhar os datasets à estratégia **3-2-1** já existente em [`homelab/systems/backups/`](file:///Users/raltmeyer/dev/raltmeyer/homelab/systems/backups/README.md).

---

## 1. Regra de Ouro de Armazenamento do Immich

| Componente | Onde Fica | Protocolo / Disco | Motivo Técnico |
| :--- | :--- | :--- | :--- |
| **PostgreSQL (`VectorChord`)** | **Disco local da VM `303`** (`/opt/immich/pgdata`) | Disco virtual `scsi1` dedicado no SSD/NVMe do `jupiter` (`cache=none`, `iothread=1`, `discard=on`) | **Nunca rodar Postgres em NFS** (risco real de corrupção de índices vetoriais e travamento por flock/latência). |
| **Cache ML (modelos CLIP/Face)** | **Disco local da VM `303`** (`/opt/immich/model-cache`) | Disco OS `scsi0` da VM | ~2–4 GB regeneráveis; carregamento rápido na inicialização. |
| **Originais (`library/`, `upload/`, `profile/`) + DB Backups (`backups/`)** | **`altmeyer-nas` (`10.10.1.54`)** → `/mnt/altmeyer_data/immich/library` | **NFSv4** (tráfego intra-host no `jupiter`) | **Dados insubstituíveis (Tier 1).** Aproveita `5.66 TB` livres em RAIDZ1 + Snapshots ZFS + ZFS PUSH `pbs-master` + Google One 5 TB (`rclone crypt`). |
| **Derivados regeneráveis (`thumbs/`, `encoded-video/`)** | **`altmeyer-nas` (`10.10.1.54`)** → `/mnt/altmeyer_data/immich-cache` *(ou disco local se acervo < 50k fotos)* | **NFSv4** em dataset **separado** *(não sincronizado com Google One!)* | Thumbnails e vídeos transcodificados ocupam ~10–15% do tamanho da biblioteca e podem ser **100% regerados** via UI do Immich. Separar em outro dataset evita desperdiçar cota do Google One 5 TB e do `pbs-master`! |

> [!TIP]
> **Por que usar `IMMICH_MEDIA_LOCATION` com sub-mounts separados?**
> O Immich v1.120+ permite montar subpastas específicas dentro de `/usr/src/app/upload` (especialmente `/usr/src/app/upload/thumbs` e `/usr/src/app/upload/encoded-video`) em volumes/datasets distintos — basta manter um arquivo `.immich` de verificação em cada ponto de montagem (o Immich verifica esse arquivo no boot para evitar gravar em mount desconectado!).

---

## 2. Layout de Datasets ZFS no `altmeyer-nas` (`10.10.1.54`)

Criar dois datasets distintos no pool `altmeyer_data` (4× 3 TB WD Purple RAIDZ1, `5.66 TB` livres):

| Dataset ZFS | Tuning ZFS Recomendado | Export NFS | Snapshots ZFS | Réplica `pbs-master` | Google One 5 TB (`rclone crypt`) |
| :--- | :--- | :--- | :---: | :---: | :---: |
| **`altmeyer_data/immich`** | `compression=lz4`, `atime=off`, `recordsize=1M` (ideal para fotos/vídeos grandes) | NFSv4 restrito ao IP `10.10.1.52/32` (`maproot=root` ou UID/GID dedicado `1000:1000`) | **Tier 1:** Semanal Ter `23:15` (8 semanas) | **Sim** (Ter & Qui `23:30`, `readonly=on`) | **Sim** (Domingo `02:50`, `rclone crypt`, `--max-transfer=700G`) |
| **`altmeyer_data/immich-cache`** | `compression=lz4`, `atime=off`, `recordsize=128K` (thumbs pequenos + vídeos) | NFSv4 restrito ao IP `10.10.1.52/32` | **Tier 2:** Semanal Ter `23:20` (4 semanas) | **Não** *(regenerável)* | **Não** *(regenerável)* |

### Estrutura de Pastas Montadas na VM `303` (`/mnt/immich/`)

```text
/mnt/immich/data/               ← NFS altmeyer_data/immich (Tier 1 — 3-2-1 completo)
├── library/                    # Fotos/vídeos organizados por Storage Template (por usuário)
├── upload/                     # Staging de uploads ativos
├── profile/                    # Avatares dos usuários
├── backups/                    # Dumps automáticos diários do PostgreSQL do Immich (immich-db-backup-*.sql.gz)
└── .immich                     # Arquivo sentinela obrigatório

/mnt/immich/cache/              ← NFS altmeyer_data/immich-cache (Tier 2 — regenerável)
├── thumbs/                     # Thumbnails WebP/JPEG gerados pelo Immich
├── encoded-video/              # Vídeos transcodificados
└── .immich                     # Arquivo sentinela obrigatório
```

### Opções de Montagem NFS no `/etc/fstab` da VM `303`

```fstab
10.10.1.54:/mnt/altmeyer_data/immich        /mnt/immich/data   nfs4  rw,hard,intr,noatime,rsize=1048576,wsize=1048576,_netdev,x-systemd.automount  0  0
10.10.1.54:/mnt/altmeyer_data/immich-cache  /mnt/immich/cache  nfs4  rw,hard,intr,noatime,rsize=1048576,wsize=1048576,_netdev,x-systemd.automount  0  0
```

> **Proteção contra boot antes do NAS:** A unit `docker.service` (ou um `systemd` drop-in `immich.service`) deve declarar `RequiresMountsFor=/mnt/immich/data /mnt/immich/cache` para que o Immich nunca inicie se o NFS estiver indisponível.

---

## 3. Acervos Existentes (`users_rogerio` 843 GB / `users_celita` 14.6 GB): Como Migrar sem Duplicar?

No `altmeyer-nas`, já existem `843 GB` em `users_rogerio` e `14.6 GB` em `users_celita`. Antes de ingerir fotos antigas no Immich, existem **duas estratégias** (que podem ser combinadas):

| Estratégia | Como Funciona | Prós | Contras | Recomendação |
| :--- | :--- | :--- | :--- | :--- |
| **A. External Library (Somente Leitura)** | Monta uma subpasta existente (ex.: `users_rogerio/Fotos` via NFS `:ro`) como *External Library* no Immich do usuário. | ✅ **Zero duplicação de espaço**; mantém estrutura de pastas antiga intacta; excelente para testar o Immich rapidamente. | ⚠️ Não permite deletar/editar arquivo original pelo app mobile; organização fica fora do Storage Template do Immich. | **Ideal para Fase Piloto** e arquivos históricos fechados (ex.: fotos de 2005–2023). |
| **B. Importação Nativa (`immich-go` / Upload)** | Importa fotos antigas (ou Google Takeout) via CLI `immich-go` para a biblioteca nativa do Immich (`altmeyer_data/immich/library`), depois arquiva/remove a cópia antiga. | ✅ Experiência 100% nativa (deduplicação SHA-1, Storage Template `{{y}}/{{MM}}/{{filename}}`, gerenciamento completo pelo app). | ⚠️ Duplica espaço temporariamente durante a migração até limpar a pasta antiga. | **Ideal para fotos novas (celulares)** e para consolidar definitivamente após validar o piloto. |

> **Recomendação prática:**
> 1. **Fotos novas de todos os celulares:** sempre **Upload Nativo** para `altmeyer_data/immich/library` com **Storage Template** habilitado (`{{y}}/{{y}}-{{MM}}/{{filename}}`) — assim os arquivos no NAS ficam legíveis e organizados por ano/mês mesmo sem o Immich!
> 2. **Acervo histórico existente no NAS (`users_rogerio` / `users_celita`):** começar como **External Library (`:ro`)** para validação zero-risco e, quando estiver satisfeito, migrar seletivamente com `immich-go` (com deduplicação automática) e liberar o espaço antigo.

---

## 4. Projeção de Capacidade & Impacto nos Backups 3-2-1

| Destino | Capacidade Livre Hoje | Consumo Estimado Immich (Ano 1–2) | Margem Restante | Ação Necessária |
| :--- | :---: | :---: | :---: | :--- |
| **`altmeyer_data` (`truenas`)** | **`5.66 TB`** | `300 GB – 1.2 TB` (líquido, evitando duplicação) | `~4.4 – 5.3 TB` livres | Confortável (abaixo de 50% do pool). |
| **`backup-pool` (`pbs-master`)** | **`~2.24 TB`** | `300 GB – 800 GB` (somente `altmeyer_data/immich`, sem cache) | `~1.4 – 1.9 TB` livres | Monitorar alerta de 80% no Prometheus; **não** replicar `immich-cache`. |
| **Google One Offsite (`5 TB`)** | **`~3.8 TB`** *(~1.2 TB usados hoje)* | `300 GB – 1.2 TB` (`rclone crypt` de `altmeyer_data/immich`) | `~2.6 – 3.5 TB` livres | Adicionar 1 nova Cloud Sync Task no `deploy.sh --target truenas` (Domingo `02:50`, `--max-transfer=700G`). |

### Consistência do Banco de Dados no Backup (RPO ≤ 24h)
- O próprio Immich possui **Backup Automático do PostgreSQL embutido** (*Administration → Settings → Backup Settings*, habilitado por padrão às `02:00`, retenção `14 dias`), gravando dumps consistentes `immich-db-backup-YYYYMMDD.sql.gz` diretamente em `/mnt/immich/data/backups/` (no TrueNAS!).
- Com isso, **mesmo se o SSD local da VM `303` falhar completamente**, tanto os originais (`library/`) quanto o dump completo do PostgreSQL (`backups/`) estão protegidos no TrueNAS, na réplica ZFS do `pbs-master` e no Google One 5 TB!
- Adicionalmente, a VM `303` entra no job diário de backup do **Proxmox Backup Server (`pbs-master`)** às `02:00` (e pull para `pbs-secondary`).
