# ◢ NEXUS CAPTURE ENGINE — NCE-1

**Moteur de capture vidéo déterministe et scellé cryptographiquement, pour Linux.**
Conçu pour dépasser OBS Studio sur trois points où OBS ne peut pas suivre :
l'architecture, la déterminisation temporelle, et la **preuve d'intégrité**.

> *« Ce n'est plus un logiciel de screencast — c'est un système souverain de preuve vidéo. »*

---

## Pourquoi NCE-1 (et pas OBS)

| Limite OBS Studio | Réponse NCE-1 |
|---|---|
| Monolithe : UI et capture dans le même process | 3 processus découplés : `nced` (moteur), `nce-sentinel` (scellement), UI web (contrôle) |
| L'UI peut bloquer l'encodage | Le moteur tourne **sans UI** ; l'UI n'est qu'un client WebSocket jetable |
| Dérive A/V sur les longues sessions | Pacing **CFR par horloge monotone** : 450 trames / 15 s = 450 trames dans le conteneur, zéro dérive par construction |
| Impossible de prouver qu'une vidéo n'a pas été retouchée | **Scellé Ed25519 + SHA-256** : fichier, contenu trame par trame, chapitres |

---

## Architecture

```
┌──────────────────────────────────────────────────────────────────┐
│  nced (Rust, daemon)                                             │
│                                                                  │
│  [capture]──►[engine]──►[SHA-256 en flux]──►[ffmpeg]──► .mp4     │
│   pacing CFR   filtres    hachat contenu     VAAPI/NVENC/x264    │
│   X11/test     1 passe    + chapitres       (auto-détecté)       │
│                    │                                             │
│                    ├──► preview JPEG ──► WebSocket (binaire)     │
│                    └──► stats 2 Hz ────► WebSocket (JSON)        │
│                                                                  │
│  IPC : Unix Socket (JSON-RPC 2.0, \n-délimité)  ◄── ncectl       │
│  UI  : http://127.0.0.1:7860  (HTML embarqué, zéro dépendance)   │
└───────────────┬──────────────────────────────────────────────────┘
                │ manifeste JSON (stdin)
┌───────────────▼──────────────────────────────────────────────────┐
│  nce-sentinel (processus séparé)                                 │
│  SHA-256 conteneur + signature Ed25519 ──► fichier .nce.sig      │
└──────────────────────────────────────────────────────────────────┘
```

**Chaîne de traitement vidéo** (`nce-filters`) — une seule passe mémoire par pixel :

```
recadrage ─► miroirs/rotation ─► rééchantillonnage bilinéaire ─► chroma key
          ─► LUT couleur (lum/contraste/sat/gamma/négatif/N&B) ─► overlay bitmap
```

Deux chemins compilés séparément (`pass_lut` : géométrie identité = LUT pures,
rapides ; `pass_full` : cas général). La police overlay 8×16 est **embarquée**
(générée depuis DejaVu Sans Mono, 1,5 Kio).

---

## Démarrage rapide

```bash
# 1. build (Rust 1.75+ et ffmpeg requis)
cargo build --release

# 2. clés de scellement Ed25519 (une seule fois)
./target/release/nce-sentinel keygen

# 3. preuve headless immédiate : mire → filtres → h264 → scellé → vérification
./target/release/nced --record-demo 6

# 4. daemon complet + UI
./target/release/nced                # → http://127.0.0.1:7860
```

Sur un bureau X11 (Linux Mint), la source `x11` capture l'écran réel ;
sans écran (serveur, CI, sandbox), la mire de test déterministe prend le relais.

## Pilotage CLI (`ncectl`)

```bash
ncectl status                          # état, stats, dernier scellé
ncectl rec x11 --fps 60                # enregistrer l'écran
ncectl rec test --profile gaming       # mire, profil Gaming
ncectl config '{"color":{"brightness":0.2}}'    # filtres EN DIRECT pendant le REC
ncectl chapter "partie 2"              # marquer un chapitre (hashé séparément)
ncectl snap screenshot.jpg             # instantané de la trame traitée
ncectl stop                            # arrêt + scellé Ed25519
ncectl verify video.mp4                # vérification (exit 2 = E_INTEGRITY)
```

## L'UI (http://127.0.0.1:7860)

- **Aperçu live** (JPEG binaires sur WebSocket, ~10 fps)
- **Palette de commandes `Ctrl+K`** — tout au clavier (`R` REC, `S` stop, `K` chapitre, `Espace` pause)
- Filtres en direct : onglets **Couleur / Chroma / Cadrage / Overlay**
- Cadrage : offsets, ratios 16:9 · 4:3 · 1:1, rotation 90/180/270, miroirs, sortie 1080p/720p/480p
- Barre de statut : FPS pipeline, FPS encodeur, débit, trames perdues, latence, empreinte du scellé
- **Build Capture** : armement en un clic

## Build Capture (workflow « je démontre mon travail en vidéo »)

```bash
ncectl buildwatch on                   # armer
cargo build                            # ← n'importe quel build (cargo, make, docker, ninja, go, npm…)
#   → REC démarre tout seul, overlay « projet · branche@commit »
#   → à la fin du build : arrêt automatique + scellé automatique
```

Détection par balayage `/proc` (2 Hz, < 1 ms), motifs personnalisables :
```bash
ncectl buildwatch pat 'cargo build|make|cmake --build|docker build'
```

## Le scellé (`.nce.sig`)

Chaque enregistrement produit un manifeste signé :

```jsonc
{
  "manifest": {
    "nce": 1,
    "video":   { "name": "demo.mp4", "size": 240846,
                 "sha256": "0498cd83…" },        // hachage du conteneur
    "content_sha256": "d35cbece…",               // flux des trames TRAITÉES (pré-encodage)
    "content_frames": 154, "fps": 30,
    "chapters": [ { "name": "intro", "sha256": "4ed8c416…" }, … ]
  },
  "public_key": "cd4e71b9…",                     // Ed25519
  "signature":   "9ee0641e…"                     // signature du manifeste
}
```

- **Clé privée** : `~/.local/share/nce/keys/nce_ed25519.key` (chmod 600), générée localement — aucun cloud.
- **Vérification** : `ncectl verify video.mp4` → exit 0 `INTÉGRITÉ PROUVÉE`, exit 2 `E_INTEGRITY` si **un seul bit** a changé (fichier *ou* manifeste).
- Les hashs de contenu/chapitres portent sur les trames *avant* encodage : ils attestent ce que le moteur a vu, chapitre par chapitre.

## Encodage

Sonde matérielle au démarrage (`auto`) : **VAAPI** → **NVENC** → libx264.
Profil *Ultra-Low-Latency* : `zerolatency + ultrafast`. L'audio est optionnel
(`--audio pulse:default` / paramètre RPC `audio`).

| Profil | fps | Encodeur | Usage |
|---|---|---|---|
| Build | 30 | x264 | captures automatiques de builds |
| Tuto | 30 | auto | qualité max + horloge |
| Facecam | 30 | auto | chroma key préréglé |
| Gaming | 60 | auto (matériel) | fluidité |
| Ultra-Low-Latency | 60 | x264 zerolatency | latence minimale |

## Performance (mesurée, sandbox 2 vCPU — voir BENCHMARK.md)

- **Zéro dérive par construction** : 15 s @ 30 fps demandées → 450 trames écrites, 0 perdue (pacing CFR + comptage).
- Pipeline mono-cœur : identité 940 Mpx/s, couleur 258 Mpx/s, overlay 936 Mpx/s
  (le 1080p60 temps réel = 124 Mpx/s → marge 2–7×).
- Chemins lourds scalaires (chroma key 38 Mpx/s, rotation 41 Mpx/s sur ce vCPU faible) :
  temps réel garanti jusqu'à 720p30 ; sur matériel moderne ces chiffres montent de 3–5×.
- Surcoût NCE-1 vs ffmpeg nu (hachage SHA-256 de chaque trame + filtres + preview + IPC) : ~15 ms/trame sur ce vCPU.

## Tests

21 tests unitaires : filtres (identité, LUT, recadrage, rotations pixel-exactes,
chroma key, overlay, déterminisme de la mire), scellé (sceller/vérifier, falsification
fichier, falsification manifeste, absence de scellé, idempotence clés), encodeur
(construction des lignes de commande ffmpeg pour x264/VAAPI/NVENC/audio/low-latency).

```bash
cargo test                 # 21 tests
cargo run --release -p nce-filters --example bench   # benchmark pipeline
```

## Déploiement systemd

```bash
sudo cp systemd/nce.service /etc/systemd/system/
sudo systemctl enable --now nce        # démarrage auto, restart automatique
```

---

## Arborescence

```
nce-1/
├── crates/
│   ├── nce-ipc/        # protocole JSON-RPC partagé (types sérialisés)
│   ├── nce-filters/    # pipeline vidéo : cadrage, filtres, chroma, overlay, mire
│   ├── nce-sentinel/   # scellé SHA-256 + Ed25519 (lib + CLI)
│   ├── nce-core/       # nced : moteur, IPC UDS, serveur HTTP/WS, buildwatch
│   └── ncectl/         # client CLI
├── ui/index.html       # UI complète en UN fichier (servie par nced)
├── scripts/gen_font.py # génération de la police bitmap embarquée
├── systemd/nce.service # unité systemd (auto-restart)
├── docs/PROTOCOL.md    # spécification du protocole IPC
├── BENCHMARK.md        # mesures détaillées + méthodologie
└── README.md
```

## Limites actuelles (honnêteté d'ingénieur)

- La capture X11 passe par `XGetImage` (copie) — le chemin DMA-BUF/KMS sans copie
  est l'évolution prévue ; VAAPI/NVENC sont déjà branchés côté encodage.
- L'audio est supporté côté encodeur mais il n'y a pas encore de mélangeur ni de
  capture micro dédiée (PipeWire).
- Le chroma key et la rotation sont scalaires (pas encore SIMD) — temps réel
  garanti à 720p30 sur ce sandbox, 1080p60 sur matériel moderne.
- Wayland : la source écran X11 ne fonctionne pas sous Wayland natif (prévoir
  xdg-desktop-portal ou PipeWire comme future source).

## Licence

MIT OR Apache-2.0. FFmpeg reste sous ses licences respectives.
