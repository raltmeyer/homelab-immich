# 04 — Arquitetura Multi-Usuário & Integração com `homelab-voice-hub`

Este documento detalha o modelo de **múltiplos usuários com privacidade garantida** e o design da **área compartilhada** consumida pelo `homelab-voice-hub` (`echo-photo-proxy` e `echo-voice-hub`).

---

## 1. Modelo Multi-Usuário & Isolamento de Privacidade

No Immich, cada usuário possui sua própria biblioteca isolada (timeline, pessoas/rostos, mapa, favoritos, lixeira, backup mobile e cota de disco). Por padrão, **nenhum usuário vê fotos de outro usuário** — nem mesmo o administrador pela UI padrão.

### Matriz de Contas Planejada

| Usuário | Papel | Cota Sugerida | Storage Label (Pasta no NAS) | Uso Principal |
| :--- | :--- | :---: | :--- | :--- |
| **`rogerio`** (`rogerio@altmeyer.local`) | **Admin** | Sem limite *(ou 2 TB)* | `rogerio` | Administração do sistema, backup iPhone 15 Pro Max / Fold 7, acervo pessoal |
| **`celita`** (`celita@altmeyer.local`) | **User** | `500 GB` *(ajustável)* | `celita` | Backup automático iPhone Celita, biblioteca pessoal privada |
| **`marina`** *(ou demais familiares)* | **User** | `250 GB` *(ajustável)* | `marina` | Conta individual futura (pode ter álbum próprio para o quarto) |
| **`display-frame`** (`display-frame@altmeyer.local`) | **User (Conta de Serviço)** | **`5 GB`** *(não faz uploads)* | `display-frame` | **Única conta acessada pelo `homelab-voice-hub`.** Recebe apenas álbuns compartilhados explicitamente como *Viewer*. |

### Storage Template Recomendado (Global)
Em *Administration → Settings → Storage Template*:
```text
{{y}}/{{y}}-{{MM}}/{{filename}}
```
Combinado com o *Storage Label* de cada usuário, os arquivos no TrueNAS ficam organizados de forma humana e navegável:
```text
/mnt/altmeyer_data/immich/library/
├── rogerio/2026/2026-12/IMG_4821.HEIC
├── celita/2026/2026-12/IMG_9102.HEIC
└── marina/2026/2026-12/IMG_0014.JPG
```

### Partner Sharing (Opcional entre Familiares)
- Rogério e Celita podem ativar **Partner Sharing** entre si (com opção de exibir ou não na timeline principal), **sem jamais ativar Partner Sharing com `display-frame`**.
- Assim, fotos sensíveis, documentos fotografados ou capturas de tela **nunca** vazam para as telas da casa (ESP32, Echo Show, TV da sala).

---

## 2. Arquitetura da Área Compartilhada ("Porta-Retrato da Casa")

O fluxo de curadoria foi desenhado para ser **sem fricção** no dia a dia da família e **100% seguro** do ponto de vista de credenciais:

```mermaid
flowchart LR
    subgraph Family["Curadoria no Celular (App Immich)"]
        R["Rogério"] -->|"1 toque: Adicionar ao Álbum"| ALB_CASA["Álbum: Casa - Porta-Retrato"]
        C["Celita"] -->|"1 toque: Adicionar ao Álbum"| ALB_CASA
        R & C -.->|"Opcional"| ALB_SALA["Álbum: Sala - TV"]
        R & C -.->|"Opcional"| ALB_MARINA["Álbum: Quarto Marina"]
    end

    subgraph ServiceAcct["Conta Isolada no Immich"]
        DF["Usuário: display-frame<br/>(Papel: Viewer nos álbuns)<br/>API Key Scoped (Read-Only)"]
    end

    subgraph VoiceHub["VM 302: echo-hub (10.10.1.51)"]
        PP["echo-photo-proxy (:8085)<br/>Provider: immich<br/>Smart-Crop Lanczos + Disk Cache"]
        VH["echo-voice-hub (:8765)<br/>Tool opcional: trocar álbum / busca"]
    end

    subgraph Edge["Dispositivos (Zero Credenciais Immich)"]
        CYD["cyd-28-desk (240x180 JPG)"]
        SQ["sq480-wall (480x480 JPG)"]
        ECHO["Echo Show 5/8 (WebP)"]
        TV["TV Sala 1080p/4K (WebP)"]
    end

    ALB_CASA & ALB_SALA & ALB_MARINA -->|"Shared (Viewer)"| DF
    DF -->|"REST API + Bearer/x-api-key"| PP
    VH -.->|"MQTT cmd / album"| PP
    PP --> CYD & SQ & ECHO & TV
```

### Como Configurar os Álbuns Compartilhados
1. Criar o álbum principal **`Casa - Porta-Retrato`** (dono: `rogerio`).
2. Compartilhar com:
   - `celita` → permissão **Editor** (pode adicionar e remover fotos direto do app iOS/Android).
   - `display-frame` → permissão **Viewer** (somente leitura).
3. *(Opcional — Multi-Sala)* Criar álbuns específicos por ambiente (`Sala - TV`, `Quarto Marina`, `Viagens`), todos compartilhados como **Viewer** com `display-frame`.
4. Logar como `display-frame` → *Account Settings → API Keys → New API Key*:
   - Nome: `echo-photo-proxy-ro`
   - **Permissões mínimas (Least Privilege):** `album.read`, `asset.read`, `asset.view`, `asset.download` *(e `search.smart` apenas se ativar busca por voz)*.
   - **Proibidas:** qualquer permissão de `write`, `delete`, `admin` ou `user.*`.
5. Armazenar a API Key no **HashiCorp Vault** (`secret/app_echo_hub_production`), nunca em Git.

---

## 3. Design Técnico: Integração no `echo-photo-proxy` (`services/photo-proxy/`)

Hoje o [`services/photo-proxy/app/main.py`](../../services/photo-proxy/app/main.py) lê apenas uma pasta local (`/photos`). A evolução proposta mantém **100% de retrocompatibilidade** com todos os endpoints (`/health`, `/profiles`, `/manifest.json`, `/photo/{id}`, `/latest`, `/rescan`, `/metrics`) e com todos os firmwares ESP32/Echo/TV já existentes.

### 3.1 Novas Variáveis de Ambiente (`echo-photo-proxy`)

| Variável | Exemplo | Onde Fica | Descrição |
| :--- | :--- | :--- | :--- |
| `PHOTO_SOURCE_MODE` | `immich` \| `local` \| `hybrid` | `docker-compose` / `.env` | `local` mantém comportamento atual; `immich` usa API do Immich; `hybrid` combina ambos com fallback. |
| `IMMICH_URL` | `http://immich.altmeyer.local:2283` | `.env` (via Vault) | URL base interna do servidor Immich. |
| `IMMICH_API_KEY` | `<scoped-ro-key>` | **Vault** (`app_echo_hub_production`) | Chave somente leitura da conta `display-frame`. |
| `IMMICH_DEFAULT_ALBUM` | `Casa - Porta-Retrato` *(ou UUID)* | `config` / `.env` | Álbum padrão usado quando `?album=` não é especificado. |
| `IMMICH_ALBUM_MAP` | `{"casa":"<uuid1>","sala":"<uuid2>","marina":"<uuid3>"}` | `config` / `.env` | Mapeamento amigável de nomes curtos para UUIDs de álbuns (ou descoberta automática por `albumName`). |
| `IMMICH_RESCAN_SECONDS` | `300` | `docker-compose` | Intervalo de sincronização da lista de assets do(s) álbum(ns). |
| `IMMICH_FETCH_SIZE` | `preview` *(padrão)* \| `original` | `docker-compose` | Para ESP32/Echo (`≤1280px`), baixar `thumbnail?size=preview` (~1440px JPEG, ~150 KB) em vez de HEIC/RAW de 20 MB! Usar `original` apenas para `tv4k`. |

### 3.2 Fluxo de Consumo da API do Immich (`ImmichPhotoSource`)

1. **Descoberta de Álbuns (`GET /api/albums?shared=true`):**
   - Header `x-api-key: $IMMICH_API_KEY`.
   - Mapeia os álbuns visíveis para `display-frame` (`id`, `albumName`, `assetCount`).
2. **Listagem de Assets (`GET /api/albums/{album_id}`):**
   - Filtra `asset.type == "IMAGE"` (ignora vídeos para porta-retratos estáticos).
   - Extrai `photo_id = asset["id"]` (UUID estável), `filename = asset["originalFileName"]`, `captured_at = asset["fileCreatedAt"]`, `checksum = asset["checksum"]`.
3. **Download & Pré-Escala sob Demanda (`get_or_render`):**
   - Verifica se `/cache/<profile>/<photo_id>.<fmt>` já existe em disco.
   - Em **cache miss**, baixa `GET /api/assets/{photo_id}/thumbnail?size=preview` (ou `GET /api/assets/{photo_id}/original` se `profile == "tv4k"`).
   - Aplica exatamente o mesmo pipeline atual (`ImageOps.exif_transpose` → `RGB` → `ImageOps.fit` Lanczos → JPEG baseline `4:2:0` para ESP32 ou WebP para Echo/TV) e grava atomicamente em `/cache/`.
4. **Resiliência Offline & Cache Stale-While-Error:**
   - O índice de metadados é salvo em `/cache/immich_index.json`.
   - Se o Immich ficar temporariamente inacessível (manutenção/upgrade), o `photo-proxy` continua servindo todos os itens já presentes em `/cache/` sem retornar erro 500 para os displays!
5. **Limpeza de Cache (Eviction):**
   - Quando uma foto é removida do álbum `Casa - Porta-Retrato` no celular, no próximo `rescan` ela sai imediatamente do `/manifest.json` e do `/latest`, e um coletor remove seus arquivos órfãos de `/cache/`.

### 3.3 Novo Parâmetro Opcional `?album=<nome>`
Os clientes existentes **não precisam de nenhuma alteração** para começar a usar o Immich:
- `GET /latest?profile=cyd28_240&fmt=jpg` → continua funcionando (usa `IMMICH_DEFAULT_ALBUM`).
- `GET /latest?profile=sq480&fmt=jpg&album=marina` → permite que a tela do Quarto Marina mostre um álbum exclusivo!
- `GET /manifest.json?profile=tv4k&album=sala&shuffle=true` → TV da sala com fotos em 4K.

---

## 4. Integração Futura com Comandos de Voz (`echo-voice-hub`)

Depois que o `echo-photo-proxy` estiver estável com o Immich, o `echo-voice-hub` (`services/voice-hub/app/tools.py`) poderá expor 2 ferramentas leves usando a mesma conta restrita `display-frame`:

1. **`photos_set_album(album_name, target_room)`**:
   - Ex.: *"Mostra as fotos de viagens na sala"* → publica via MQTT `echo/<device_id>/cmd` com `{"cmd": "refresh_photo", "payload": {"album": "viagens"}}`.
2. **`photos_search_shared(query, target_room)`** *(opcional)*:
   - Consulta `POST /api/search/smart` usando a API Key da conta `display-frame` (portanto a busca CLIP só enxerga fotos **já compartilhadas** com a casa, preservando 100% da privacidade!) e exibe os resultados no display do cômodo.
