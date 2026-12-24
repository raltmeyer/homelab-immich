# 02 — Estudo Arquitetural: Integrado vs. Projeto Separado & Hospedagem

Este documento responde de forma objetiva às três decisões estruturais do projeto:
1. O Immich deve ser **integrado ao `homelab-voice-hub`** ou ser um **projeto separado consumido pelo `voice-hub`**?
2. **Onde** a stack do Immich deve rodar no homelab (`VM dedicada no jupiter` vs. `K3s production` vs. `milkyway`)?
3. Como executar a **IA do Immich (reconhecimento facial, classificação e busca semântica CLIP)** dentro do **`rogerios-mac-mini`** com aceleração nativa **Apple Silicon / CoreML**?

---

## 1. Decisão 1: Integrado ao `homelab-voice-hub` vs. Projeto Separado

### Comparação Técnica

| Dimensão | Opção 1: Integrado no `homelab-voice-hub` (VM `302` `echo-hub`) | Opção 2: Projeto Separado (`homelab-immich`), consumido pelo `voice-hub` *(RECOMENDADA)* |
| :--- | :--- | :--- |
| **Disponibilidade (Eco-Mode)** | ❌ **Crítico:** `echo-hub` roda no `saturn` (Tier 2 — desliga nos fins de semana). Celulares da família falhariam ao fazer backup de fotos no sábado/domingo. | ✅ **24/7 (Tier 0):** Immich roda no `jupiter` junto com o `altmeyer-nas`, independente do Eco-Mode do `saturn` e `mars`. |
| **Recursos de Compute** | ❌ VM `302` tem apenas 4 vCPU / 8 GB RAM / 64 GB disco e já roda 7+ containers (`voice-hub`, `whisper`, `piper`, `music-assistant`, `esphome`, `go2rtc`, `photo-proxy`, `weather-hub`). | ✅ VM dedicada com recursos isolados (4–6 vCPU, 8–12 GB RAM). Indexação ML e FFmpeg do Immich nunca travam o STT/TTS de voz nem os displays ESP32. |
| **Domínio & Ciclo de Vida** | ❌ Mistura "assistente de voz + displays IoT" com "plataforma familiar de fotos (TB de dados pessoais)". Um `make deploy` ou rebuild do `echo-hub` colocaria risco operacional no banco do Immich. | ✅ Alinhado à governança de `homelab/systems/`: cada domínio tem seu repositório Golden Source (`homelab-immich`), seu CI/CD, seus segredos no Vault e seu plano de DR. |
| **Segurança & Privacidade** | ⚠️ Container do Immich (com acesso a todas as bibliotecas privadas) na mesma VM/rede Docker dos serviços de voz e telas. | ✅ **Isolamento forte:** `echo-photo-proxy` acessa o Immich apenas via **HTTPS/HTTP REST** usando uma **API Key somente leitura** de uma conta restrita (`display-frame`). |
| **Integração com `voice-hub`** | Acoplada via filesystem/rede local. | ✅ **Desacoplada via API REST oficial do Immich** + cache local em disco no `echo-photo-proxy`. Se o Immich reiniciar, as telas continuam funcionando normalmente pelo cache. |

### Veredito da Decisão 1
> **Projeto Separado (`homelab-immich`), consumido pelo `homelab-voice-hub`.**
>
> O Immich é uma **plataforma de dados pessoais da família (Tier 0)**; o `homelab-voice-hub` é apenas **um dos consumidores** (para porta-retratos digitais e comandos de voz sobre a área compartilhada).

---

## 2. Decisão 2: Onde Hospedar o Immich no Homelab?

Foram avaliadas as três plataformas reais em **Tier 0 (24/7)** disponíveis hoje:

| Critério | Opção A: VM Dedicada Docker Compose no `jupiter` *(RECOMENDADA)* | Opção B: Kubernetes `k8s-production` (`10.10.3.81`, FluxCD + Democratic-CSI) | Opção C: Reaproveitar VM `203` (`milkyway`, Docker no `jupiter`) |
| :--- | :--- | :--- | :--- |
| **Suporte Oficial Immich** | 🥇 **Oficial (Tier 1)** — Docker Compose é o método primário testado e suportado pelo projeto Immich. | ⚠️ Helm chart comunitário; upgrades com migração de `VectorChord` exigem intervenção manual mais cuidadosa. | 🥇 Docker Compose oficial. |
| **Localidade de Rede com o NAS** | 🥇 **Excelente:** `VM 303` e `truenas` (`VM 204`) ficam no **mesmo host `jupiter`** (tráfego NFS intra-host em `vmbr0`, latência < 0.2 ms, sem saturar o switch 2.5GbE). | 🟡 `k8s-prod-worker-1` (`VM 582`) está no `jupiter`, mas o control-plane (`VM 581`) está na `risa`. | 🥇 Também está no `jupiter`. |
| **Capacidade de RAM/CPU** | ✅ Dedicada: 4–6 vCPU, 8–12 GB RAM sem competir com outros serviços. | ❌ `VM 582` tem apenas **9 GB RAM totais** para todo o cluster de produção; exigiria upgrade para 16–20 GB RAM antes do deploy. | ⚠️ `milkyway` tem 3 vCPU / 10 GB RAM compartilhados com outros containers Docker. |
| **Banco de Dados (`VectorChord`)** | ✅ SSD/NVMe local da VM (`jupiter-S11NV-zfss` ou `jupiter-S22SS-zfss`) com `cache=none` + dump diário gravado no TrueNAS. | ✅ PVC `truenas-iscsi` (RWO) via Democratic-CSI, porém com maior complexidade de DR/restore de volume iSCSI. | ⚠️ Compartilha disco SATA (`jupiter-S21SS-zfss`) e IOPS com outros apps. |
| **Backup & DR** | ✅ Backup diário da VM no PBS + dataset NFS `altmeyer_data/immich` em Snapshots ZFS + ZFS PUSH `pbs-master` + Google One 5 TB. | ✅ PVCs no TrueNAS têm snapshots, mas restaurar PVC CSI + Helm release é mais lento que subir Compose + mount NFS. | ⚠️ Restore da VM `milkyway` afeta outros serviços hospedados nela. |
| **Consistência com o Homelab** | ✅ Replica exatamente o modelo bem-sucedido do `homelab-voice-hub` (`deploy/`, `Makefile`, `sync-secrets.sh` via Vault, `homelab/systems/immich/`). | ✅ Alinhado ao `homelab-k8s-gitops` / FluxCD / ESO. | 🟡 Menos padronizado. |

### Veredito da Decisão 2
> **Opção A — VM dedicada no `jupiter` (`VM 303`, `immich.altmeyer.local`, `10.10.1.52/20`) rodando Docker Compose oficial.**
>
> **Quando considerar a Opção B (K3s `production`)?** Apenas se você decidir expandir `k8s-production-worker-1` (`VM 582`) para 16–20 GB RAM + 8 vCPU e quiser gerenciar o Immich 100% via FluxCD/ESO em `homelab-k8s-gitops`. Mesmo nesse cenário, a arquitetura de storage (seção 03) e a integração multi-usuário com o `voice-hub` (seção 04) permanecem idênticas.

---

## 3. Decisão 3: IA do Immich Dedicada no `rogerios-mac-mini` (Apple Silicon / CoreML)

O Immich separa de forma limpa o servidor web/ingestão (`immich-server`) do motor de IA (`immich-machine-learning`, porta HTTP `:3003`), responsável por:
- **Reconhecimento Facial** (`buffalo_l` / InsightFace — detecção + embeddings de rostos)
- **Classificação & Busca Semântica (Smart Search)** (`ViT-B-32` / `ViT-L-16-SigLIP-384` / `XLM-Roberta` multilingue para buscas em português!)
- **OCR** (extração de texto em fotos/documentos)

### Por que o `rogerios-mac-mini` é o melhor lugar do homelab para o `immich-machine-learning`

1. **Aceleração CoreML / Apple Neural Engine + Memória Unificada:**
   - Em Apple Silicon, o `immich-machine-learning` rodando **nativamente no macOS** usa o *CoreML Execution Provider* do ONNX Runtime, acelerando modelos CLIP maiores (inclusive multilingues PT-BR como `XLM-Roberta-Large-Vit-B-16Plus` ou `ViT-SO400M-14-SigLIP-384`) com altíssima velocidade e consumo elétrico baixíssimo (~10–25 W).
2. **Alinhado ao histórico do homelab:**
   - A VM `pve-qdevice` já foi aposentada no Mac mini exatamente para liberar RAM para cargas de IA de fotos.
3. **Zero conflito com o `homelab-voice-hub`:**
   - A GTX 1070 Ti (8 GB) da VM `820` (`LLM-GPU` no `mars`) fica 100% dedicada ao Ollama (`qwen3:8b`, ~6.4 GiB VRAM) do assistente de voz, sem contenção de VRAM nem dependência do `mars`.
4. **VM `303` (`immich` no `jupiter`) mais enxuta:**
   - Sem rodar ML localmente o tempo todo, a VM `303` precisa de menos RAM/CPU em regime contínuo (4 vCPU, 6–8 GB RAM), focando em PostgreSQL `VectorChord`, Valkey, API e geração de thumbnails.

> [!CAUTION]
> **NUNCA rodar `immich-machine-learning` dentro de Docker Desktop / OrbStack / Colima no macOS!**
> Containers Docker no macOS executam dentro de uma VM Linux e **não** têm acesso ao Apple Neural Engine nem à GPU Metal/CoreML (cairiam para emulação/CPU lenta). O serviço deve rodar **nativamente no macOS** (via Python + `uv` em venv isolado, gerenciado por `LaunchAgent`/`LaunchDaemon`), expondo a porta `:3003` apenas na LAN (`10.10.0.0/20`).

### Resiliência e Failover quando o Mac mini Reiniciar ou Estiver Offline

O Immich suporta uma **lista ordenada de URLs de Machine Learning** em *Administration → Settings → Machine Learning Settings → URL*:

```text
1. http://<IP-DO-MAC-MINI>:3003            (Primário — rogerios-mac-mini, CoreML nativo)
2. http://immich-machine-learning:3003     (Fallback opcional — container CPU leve na VM 303)
```

Existem duas políticas possíveis (escolha conforme preferência operacional):
- **Política A — Mac mini Exclusivo (Mais limpa e econômica):**
  - Configurar apenas `http://<IP-DO-MAC-MINI>:3003`.
  - Se o Mac mini for desligado/reiniciado, **uploads, visualização, álbuns e `echo-photo-proxy` continuam 100% online 24/7**! Apenas os jobs de classificação/rostos das fotos novas ficam na fila do Valkey/Immich e são processados automaticamente em segundos assim que o Mac mini volta (ou via clique em *Administration → Jobs → Missing*).
- **Política B — Mac mini Primário + Fallback CPU na VM `303`:**
  - Subir o profile opcional `--profile local-ml-fallback` no Docker Compose da VM `303` como 2ª URL. Se o Mac mini ficar offline, a VM `303` assume em CPU (com limite `cpus: 2.0`, `MACHINE_LEARNING_MODEL_TTL=300` para liberar RAM quando ocioso).

> **Recomendação:** Começar com a **Política A (Mac mini Exclusivo)** para manter a VM `303` super enxuta e evitar inconsistência de modelos/cache entre duas máquinas; ativar a Política B apenas se o Mac mini passar dias desligado com frequência.

### Modelos Recomendados para Apple Silicon + Idioma Português (PT-BR)

| Tarefa | Modelo Recomendado | Por quê? |
| :--- | :--- | :--- |
| **Smart Search / Classificação** | `ViT-B-16-SigLIP2__webli` *(ou `XLM-Roberta-Base-ViT-B-32__laion5b_s13b_b90k`)* | Excelente compreensão **multilíngue (PT-BR)** para buscar *"praia"*, *"cachorro"*, *"aniversário"*, *"nota fiscal"* diretamente em português no app e no futuro pelo `voice-hub`! |
| **Reconhecimento Facial** | `buffalo_l` (padrão Immich) ou `antelopev2` | Alta precisão de detecção e agrupamento facial acelerado via CoreML. |
| **OCR** | Modelo OCR nativo do Immich (habilitado em *Machine Learning → OCR*) | Indexa texto em recibos, placas e documentos fotografados. |

---

## 4. Rede, DNS, TLS e Acesso Remoto

| Componente | Configuração Planejada | Observação |
| :--- | :--- | :--- |
| **IP & Hostname** | `10.10.1.52/20` • `immich.altmeyer.local` / `photos.altmeyer.local` | Provisionado via `homelab-dns-updater` (`dns_records.yaml` → Terraform → MikroTik + AD). |
| **Reverse Proxy & HTTPS** | **Caddy** ou **Nginx** local na VM `303` (ou roteamento via `web-gateway` VM `806`) expondo `:443` → `127.0.0.1:2283` com `client_max_body_size 50000M` (upload de vídeos 4K longos) e WebSockets habilitados. | HTTPS é recomendado para recursos PWA, clipboard e boa prática; na LAN também funciona em HTTP se necessário durante bootstrap. |
| **Acesso Mobile em Casa** | App oficial **Immich** (iOS / Android) configurado com URL primária `https://photos.altmeyer.local` (ou `http://10.10.1.52:2283`). | Upload automático em Wi-Fi doméstico (`SSID` de casa), sem depender de internet externa. |
| **Acesso Mobile Fora de Casa** | **Tailscale** (`10.10.0.0/20`) — zero portas TCP abertas no MikroTik RB3011, preservando a postura *Stealth Inbound Surface* do homelab. | **Atenção:** `tailscale-gateway` (`VM 199`) hoje roda no `saturn` (Tier 2). Para acesso remoto 24/7 nos fins de semana, recomenda-se migrar a `VM 199` para `jupiter` ou `risa` (Tier 0) em uma task complementar, ou manter o backup mobile restrito ao Wi-Fi de casa. |
| **WebSockets & Timeouts** | Proxy configurado com `proxy_read_timeout 600s`, `proxy_send_timeout 600s` e `Upgrade`/`Connection` headers. | Necessário para progresso em tempo real de jobs e uploads de vídeos grandes. |
