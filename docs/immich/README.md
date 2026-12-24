# Estudo & Plano de Implementação — Stack Completa do Immich

Documentação técnica de estudo arquitetural, auditoria de infraestrutura e plano de implementação completo para o **Immich** no homelab `altmeyer.local`, considerando **múltiplos usuários** e uma **área compartilhada segura** consumida pelo `homelab-voice-hub` (`echo-hub`).

---

## Resumo Executivo das Decisões

| Pergunta / Eixo | Decisão Recomendada | Justificativa Principal |
| :--- | :--- | :--- |
| **Integrado no `homelab-voice-hub` ou Projeto Separado?** | **Projeto Separado** (repositório e VM dedicados), **consumido pelo `voice-hub`** via API REST | Separa dados pessoais críticos 24/7 (`Tier 0`) do hub de voz/telas (`saturn`, `Tier 2` Eco-Mode), isola picos de CPU/RAM de ML/transcoding e mantém o princípio `Hub-Only Trust Boundary`. |
| **Onde hospedar o Immich?** | **VM dedicada Docker Compose no `jupiter`** (`Tier 0`, 24/7 — ex.: `VM 303`, `10.10.1.52`) | `jupiter` é 24/7 (20C/40T, 94 GiB RAM) e hospeda o `altmeyer-nas` (`VM 204`). Tráfego NFS entre Immich e TrueNAS fica **100% intra-host** via `vmbr0` sem saturar a rede 2.5GbE. *(Alternativa K3s `production` também documentada.)* |
| **Banco de Dados (`PostgreSQL` + `VectorChord`)** | **PostgreSQL dedicado** em disco SSD/NVMe local da VM `303` *(nunca em NFS)* + dump diário no TrueNAS | O Immich exige a extensão `VectorChord` (`ghcr.io/immich-app/postgres`) com ciclo de upgrade acoplado; nunca deve compartilhar o PostgreSQL genérico (`VM 208`) nem rodar sobre NFS. |
| **Armazenamento de Mídia** | Dataset ZFS dedicado no **`altmeyer-nas` (`10.10.1.54`)**: `altmeyer_data/immich` (`5.66 TB` livres no pool) | Aproveita RAIDZ1, snapshots ZFS semanais, replicação ZFS PUSH para `pbs-master` e backup offsite criptografado no **Google One 5 TB** (`rclone crypt`), separando originais (Tier 1) de thumbnails/cache regeneráveis. |
| **Machine Learning (CLIP / Faces / Classificação)** | **Dedicado no `rogerios-mac-mini`** (macOS nativo com **CoreML / Apple Silicon Neural Engine** na porta `:3003`) + fallback CPU opcional | Aproveita a RAM liberada no Mac mini (após aposentadoria do `pve-qdevice`), aceleração CoreML/Metal nativa (muito mais rápida e eficiente que CPU Xeon), sem disputar VRAM com o Ollama (`qwen3:8b`) no `mars` e aliviando a VM `303` no `jupiter`. |
| **Multi-Usuário & Área Compartilhada para o `voice-hub`** | Contas individuais privadas + **usuário dedicado não-admin `display-frame`** + **Álbuns Compartilhados** + **API Key somente leitura** | Rogério, Celita e familiares mantêm bibliotecas 100% privadas; adicionam fotos ao álbum `Casa - Porta-Retrato` direto do celular; o `echo-photo-proxy` consome apenas esse álbum via API Key escopada, pré-escala e faz cache em disco para ESP32/Echo/TV. |

---

## Mapa da Documentação (`docs/immich/`)

| Documento | Escopo |
| :--- | :--- |
| **[01-infrastructure-audit.md](01-infrastructure-audit.md)** | Inventário auditado do homelab (`homelab/systems/`): cluster Proxmox VE 9.2, política Eco-Mode (Tier 0/1/2), `altmeyer-nas` (ZFS/capacidade), K3s + Democratic-CSI, rede/Tailscale, backups 3-2-1, Vault, Observabilidade e estado atual do `echo-photo-proxy`. |
| **[02-architecture-decision.md](02-architecture-decision.md)** | Estudo aprofundado: **Integrado vs. Projeto Separado**, matriz comparativa de hospedagem (**VM dedicada no `jupiter`** vs. **K3s `production`** vs. **`milkyway`**), arquitetura de **IA/ML nativa no `rogerios-mac-mini` (CoreML)** e topologia de rede/TLS. |
| **[03-storage-and-backup-plan.md](03-storage-and-backup-plan.md)** | Design de datasets ZFS no TrueNAS (`originais` vs. `cache/thumbs`), proteção do PostgreSQL `VectorChord`, estratégia para acervos existentes (`users_rogerio` 843 GB / `users_celita` 14.6 GB — *External Library* vs. *Native Import*), projeção de capacidade (`altmeyer_data`, `pbs-master`, Google One 5 TB) e plano 3-2-1. |
| **[04-multiuser-and-voice-hub-integration.md](04-multiuser-and-voice-hub-integration.md)** | Governança multi-usuário, privacidade, contas e cotas, arquitetura da área compartilhada (`display-frame` + álbuns compartilhados), design técnico da evolução do `echo-photo-proxy` (`:8085`) e futuras skills de voz no `echo-voice-hub` (`:8765`). |
| **[05-implementation-plan.md](05-implementation-plan.md)** | Plano de execução detalhado em **7 Fases (Fases 0 a 6)** com comandos de provisionamento, `docker-compose.yml` de referência, integração Vault/DNS/Prometheus/Loki/PBS, checklist de validação e runbook operacional. |

---

## Diagrama de Alto Nível (Arquitetura Alvo)

```mermaid
flowchart TB
    subgraph Users["Família / Clientes Multi-Usuário"]
        U1["Rogério (iPhone / Mac)<br/>Biblioteca Privada"]
        U2["Celita (iPhone)<br/>Biblioteca Privada"]
        U3["Outros Familiares<br/>Bibliotecas Privadas"]
    end

    subgraph Tier0["Tier 0 — Always-On 24/7 (jupiter — 10.10.1.19)"]
        subgraph ImmichVM["VM 303: immich (10.10.1.52) — Projeto Separado"]
            ISRV["immich-server (:2283)<br/>Web UI + REST API + Metrics"]
            IPG["PostgreSQL + VectorChord<br/>(SSD/NVMe local da VM)"]
            IVAL["Valkey / Redis<br/>(Filas & Cache)"]
            IML_FB["immich-ml CPU (Opcional)<br/>Profile local-ml-fallback"]
        end

        subgraph TrueNAS["VM 204: altmeyer-nas (10.10.1.54)"]
            ZFS_LIB["altmeyer_data/immich/library<br/>Originais + DB Dumps (Tier 1)"]
            ZFS_CACHE["altmeyer_data/immich-cache<br/>Thumbs + Transcodes (Regenerável)"]
        end
    end

    subgraph MacMini["Estação IA — rogerios-mac-mini (macOS Apple Silicon)"]
        MLMAC["immich-machine-learning (:3003)<br/>Nativo macOS (uv + ONNX CoreML)<br/>CLIP + Reconhecimento Facial + OCR"]
    end

    subgraph Tier2["Tier 2 — Eco-Mode (saturn)"]
        subgraph EchoHub["VM 302: echo-hub (saturn — 10.10.1.51)"]
            PPROXY["echo-photo-proxy (:8085)<br/>API Key display-frame (RO)<br/>Lanczos + Cache em Disco"]
            VHUB["echo-voice-hub (:8765)<br/>Comandos de Voz / MQTT"]
        end
    end

    subgraph Displays["Telas & Clientes Voice Hub (Sem acesso ao Immich)"]
        ESP["ESP32 CYD 2.8 / SQ480"]
        ECHO["Echo Show 5 / 8 & Emulator"]
        TV["TV Kiosk 1080p / 4K"]
    end

    subgraph Backups["Proteção 3-2-1"]
        PBS["pbs-master (saturn)<br/>ZFS PUSH + VM Backup"]
        GDRIVE["Google One 5 TB<br/>rclone crypt (Domingos)"]
    end

    U1 & U2 & U3 -->|"LAN / Tailscale"| ISRV
    ISRV <--> IPG
    ISRV <--> IVAL
    ISRV -->|"NFS intra-host vmbr0"| ZFS_LIB
    ISRV -->|"NFS intra-host vmbr0"| ZFS_CACHE
    ISRV -->|"ML Primário (CoreML :3003)"| MLMAC
    ISRV -.->|"ML Fallback (opcional)"| IML_FB

    PPROXY -->|"REST API (Álbum Compartilhado)"| ISRV
    VHUB -.->|"Futuro: trocar álbum / busca"| PPROXY
    ESP & ECHO & TV -->|"GET /latest & /photo (Cache local)"| PPROXY

    ZFS_LIB -->|"Ter & Qui 23:30"| PBS
    ZFS_LIB -->|"Dom 02:xx (rclone crypt)"| GDRIVE
```
