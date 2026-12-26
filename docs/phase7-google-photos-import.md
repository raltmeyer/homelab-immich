# Fase 7 — Guia Completo: Exportar do Google Photos & Importar no Immich (`immich-go`)

Manual completo e reutilizável para migrar qualquer conta **Google Photos** (via **Google Takeout**) para uma conta do **Immich** em linha de comando no **macOS** — preservando **datas originais, GPS, descrições, álbuns, favoritos, arquivados e fotos de parceiro**, com deduplicação automática SHA-1 e processamento de IA pelo **`rogerios-mac-mini` (CoreML)**.

> **Primeira migração:** `rogerio.altmeyer@gmail.com` → **`rogerio@altmeyer.com.br`**  
> **Staging atual:** 7 arquivos `.zip` (**`199 GB`**) em `/Volumes/NVME500Gb/Media/google-photos-raltmeyer/` (NVMe externo movido para o **`rogerios-mac-mini`**).

---

## Visão Geral & Capacidade

| Item | Valor / Observação |
| :--- | :--- |
| **Ferramenta** | `immich-go` (**`v0.32.0`**, binário nativo macOS `arm64`/`x86_64`, instalado em `~/.local/bin/immich-go`) |
| **Server URL (LAN)** | `http://immich.altmeyer.local:2283` *(recomendado na LAN para cargas grandes — zero overhead TLS)* |
| **Espaço no `altmeyer-nas`** | **`5.66 TiB` livres** em `altmeyer_data/immich` (comporta com folga os `199 GB`) |
| **Impacto no Backup 3-2-1** | `199 GB` cabe inteiro em **1 único ciclo** dominical do Google One (`--max-transfer=700G`) e dentro da margem livre do `pbs-master` |
| **Execução no `rogerios-mac-mini`** | Como `--pause-immich-jobs=true` pausa thumbnails e CoreML durante o upload, rodar a importação no próprio Mac mini **não** disputa CPU/RAM com o serviço `immich-ml` (`:3003`) |

---

## Parte 1 — Exportar do Google Photos (Google Takeout)

O Google Photos não oferece uma API/CLI direta para baixar a biblioteca completa com metadados originais — a exportação sempre parte do **Google Takeout**.

### 1.1 Gerar o export
1. Acesse **`https://takeout.google.com`** logado na conta Google de origem (ex.: `rogerio.altmeyer@gmail.com`).
2. Clique em **Desmarcar tudo** e marque **somente `Google Photos`**.
3. Clique em **Próxima etapa**:
   - **Frequência:** `Exportar uma vez`
   - **Tipo e tamanho do arquivo:** **`.zip`** • **`50 GB`** *(arquivos maiores reduzem a quebra de sidecars `.json` entre múltiplos zips!)*
   - **Método de entrega:**
     - **Opção A — Enviar link por e-mail:** simples para baixar pelo navegador quando o arquivo não é gigante.
     - **Opção B — Adicionar ao Google Drive *(Recomendado para bibliotecas grandes / CLI)*:** o Google grava todos os `takeout-*.zip` na pasta `Takeout/` do Google Drive, permitindo download 100% retomável via `rclone`.

### 1.2 Baixar os `.zip` via CLI (quando entregue no Google Drive)
> Links diretos de e-mail do Takeout exigem cookies autenticados e expiram rápido; para downloads de linha de comando use **Google Drive + `rclone`**:

```bash
# 1. Instalar rclone (se ainda não tiver)
brew install rclone

# 2. Configurar acesso OAuth ao Google Drive (1x só — escolha "drive" e autentique no navegador)
rclone config

# 3. Baixar TODOS os takeout-*.zip direto para o NVMe externo (retomável se a internet cair!)
rclone copy "gdrive-rogerio:Takeout" "/Volumes/NVME500Gb/Media/google-photos-raltmeyer" \
  --include "takeout-*.zip" \
  --progress \
  --transfers 2 \
  --retries 10
```

> **Regra de ouro:** **NÃO descompacte** os arquivos `.zip`! O `immich-go` lê diretamente de dentro de todos os `.zip` em conjunto e cruza os sidecars `.json` mesmo quando ficam em zips diferentes.

*(Após concluir e validar a importação no Immich, lembre-se de apagar a pasta `Takeout/` do Google Drive para liberar espaço.)*

---

## Parte 2 — Preparar a Máquina Executora (`rogerios-mac-mini`)

Conecte o NVMe externo ao **`rogerios-mac-mini`**, abra o Terminal local (ou `tmux`/`screen` para acompanhar com tranquilidade) e execute:

```bash
# 1. Atualizar o repositório local
cd ~/dev/raltmeyer/homelab-immich   # ajuste para o caminho do seu clone no Mac mini
git pull --rebase

# 2. Instalar immich-go v0.32.0 em ~/.local/bin/immich-go (sem sudo)
make import-install
# (alternativa: bash scripts/google-photos-import/install-immich-go.sh)

# 3. Confirmar que o NVMe está montado e listar todos os .zip (esperado: 7 arquivos, ~199 GB)
ls -lh /Volumes/NVME500Gb/Media/google-photos-raltmeyer/*.zip
du -sh /Volumes/NVME500Gb/Media/google-photos-raltmeyer
```

> **Dica:** mantenha o Mac mini na rede **Ethernet/cabo** (não Wi-Fi) para máxima taxa de transferência até a VM `303` (`10.10.1.52`). O script já usa **`caffeinate -dimsu`** automaticamente para impedir o macOS de suspender durante as horas de importação.

---

## Parte 3 — Criar API Key Temporária no Immich

1. Acesse **`https://photos.lab.altmeyer.com.br`** logado na conta **destino** (ex.: **`rogerio@altmeyer.com.br`**).
2. Vá em **Account Settings → API Keys → New API Key** com o nome **`takeout-import-temp`**.
3. Marque as permissões exigidas pelo `immich-go v0.32.0`:
   - `asset.read`, `asset.statistics`, `asset.update`, `asset.upload`, `asset.copy`, `asset.delete`, `asset.download`
   - `album.create`, `album.read`, `albumAsset.create`
   - `server.about`, `stack.create`, `tag.asset`, `tag.create`, `user.read`
   - **Apenas para conta admin (pausar jobs durante a carga):** `job.create`, `job.read`
4. Copie a chave **apenas para o clipboard** — **nunca** salve em arquivo, Git ou Vault.

---

## Parte 4 — Dry-Run Obrigatório (Simulação sem Upload)

```bash
bash scripts/google-photos-import/import-google-photos.sh \
  --user rogerio@altmeyer.com.br \
  --source /Volumes/NVME500Gb/Media/google-photos-raltmeyer \
  --dry-run
```
*(Atalho equivalente: `make import-rogerio-dry-run`.)*

O script executa automaticamente:
- Pede a API Key de forma **oculta** (`read -rsp`).
- Testa conectividade com `http://immich.altmeyer.local:2283/api/server/ping`.
- Consulta `GET /api/users/me` e **confirma** que a chave pertence exatamente a **`rogerio@altmeyer.com.br`** (aborta se não bater!).
- Lista a quantidade e o tamanho total dos `.zip` e executa o `immich-go --dry-run` passando **todos** os arquivos juntos.

---

## Parte 5 — Executar Importação Completa (`199 GB`)

```bash
bash scripts/google-photos-import/import-google-photos.sh \
  --user rogerio@altmeyer.com.br \
  --source /Volumes/NVME500Gb/Media/google-photos-raltmeyer
```
*(Atalho equivalente: `make import-rogerio`.)*

### O que o script garante durante a carga
- Passa **todos os 7 `.zip`** na mesma execução (cruza `.json` entre arquivos).
- Pausa jobs em background do Immich (`--pause-immich-jobs=true`) e retoma ao final.
- Preserva arquivados (`--include-archived=true`) e fotos de parceiro (`--include-partner=true`).
- Ignora lixeira (`--include-trashed=false`).
- Usa `--on-errors=continue` e `--concurrent-tasks=4` (ajustável com `--concurrency 6` se quiser mais paralelismo).
- Envolve o processo em **`caffeinate -dimsu`**.
- **Retomada segura:** se interromper (`Ctrl+C`, queda de rede, reboot), basta rodar o **mesmo comando novamente** — o Immich deduplica via SHA-1 automaticamente!

### Flags extras úteis
- `--include-unmatched` → incluir fotos legítimas que o dry-run apontar sem sidecar `.json`.
- `--no-ui` → desativar interface interativa TUI (útil se rodar em `tmux`/`nohup` redirecionando log).
- `--concurrency 6` → aumentar tarefas paralelas (padrão `4`; máximo `20`).
- `--server https://photos.lab.altmeyer.com.br` → se precisar rodar fora da LAN (via WireGuard/Tailscale).

### Solução rápida de problemas

| Sintoma | Causa provável / Ação |
| :--- | :--- |
| `ERROR: API key belongs to '...', NOT expected user '...'` | A chave colada foi gerada em outro usuário do Immich. Gere a chave na conta `rogerio@altmeyer.com.br`. |
| `ERROR: immich-go not found` | Rode `make import-install` e/ou adicione `export PATH="$HOME/.local/bin:$PATH"` no `~/.zshrc`. |
| `ERROR: Cannot reach http://immich.altmeyer.local:2283/api/server/ping` | Confira se a máquina está na LAN/VPN com DNS `10.10.1.1` ou passe `--server http://10.10.1.52:2283`. |
| Erro de permissão em `job.create`/`job.read` | Conta não-admin: adicione `--no-pause-jobs`. |
| `No .zip files found` | Confira se o NVMe montou em `/Volumes/NVME500Gb` (`ls /Volumes`). |

---

## Parte 6 — Validação Pós-Importação, Segurança & Limpeza

1. **Acompanhar filas de processamento** em **`https://photos.lab.altmeyer.com.br/admin/queues`**:
   - *Thumbnail Generation* (VM `303`)
   - *Smart Search*, *Face Detection* e *OCR* (**`rogerios-mac-mini` CoreML `:3003`**)
   - *(Para uma carga de ~199 GB, pode levar algumas horas dependendo da quantidade de vídeos 4K.)*
2. **Conferir a biblioteca** logado em `rogerio@altmeyer.com.br`:
   - Contagem de fotos/vídeos, datas antigas corretas, mapa (GPS) e álbuns importados.
   - Arquivos organizados no TrueNAS em `/mnt/altmeyer_data/immich/library/rogerio/...`.
3. **Conferir privacidade:** confirmar que **nenhuma foto privada** apareceu na conta **`display-frame`**.
4. **Revogar a API Key temporária:** em `rogerio@altmeyer.com.br` → *Account Settings → API Keys* → **deletar `takeout-import-temp`**.
5. **Conferir primeiro backup 3-2-1:** validar snapshot ZFS, réplica `pbs-master` (Ter/Qui `23:30`) e sync Google One 5 TB (Dom `02:50`) antes de apagar os `.zip` do NVMe externo (e do Google Drive, se usou `rclone`).

---

## Parte 7 — Repetir para Outras Contas da Família (ex.: `celita`)

Para contas **não-admin** (como `celita@albanus.com.br`), gere a API Key temporária na conta destino **sem** `job.create`/`job.read` e passe **`--no-pause-jobs`**:

```bash
# Dry-run
bash scripts/google-photos-import/import-google-photos.sh \
  --user celita@albanus.com.br \
  --source /Volumes/NVME500Gb/Media/google-photos-celita \
  --no-pause-jobs \
  --dry-run

# Importação real
bash scripts/google-photos-import/import-google-photos.sh \
  --user celita@albanus.com.br \
  --source /Volumes/NVME500Gb/Media/google-photos-celita \
  --no-pause-jobs
```
