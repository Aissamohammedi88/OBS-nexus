#!/usr/bin/env bash
# installer_nce.sh — compile NCE-1 (Nexus Capture Engine) depuis ses sources Rust
# et l'installe comme application locale (fenêtre native, menu Linux Mint).
# Usage : bash installer_nce.sh          (installe, compile, lance)
#         bash installer_nce.sh arret    (arrête le moteur nced)
set -euo pipefail

NOM="nce-1-linux-amd64"
ARCHIVE="${NOM}.tar.gz"
SRC="$HOME/nce-1"                       # sources extraites
OPT="$HOME/.local/opt/nce-1"            # installation
BIN="$OPT/bin"
DATA="$HOME/.local/share/nce-1"         # logs + dossier de travail
APPS="$HOME/.local/share/applications"
export PATH="$HOME/.cargo/bin:$HOME/.local/bin:$PATH"

ok(){ printf '   \033[32m✓\033[0m %s\n' "$*"; }
info(){ printf '   · %s\n' "$*"; }
die(){ printf '   \033[31m✗ %s\033[0m\n' "$*" >&2; exit 1; }
titre(){ printf '\n\033[1m%s\033[0m\n' "$*"; }

if [ "${1:-}" = "arret" ]; then
  pkill -f "$BIN/nced" && echo "nced arrêté." || echo "nced ne tournait pas."
  exit 0
fi
[ "$(uname -m)" = "x86_64" ] || die "Architecture $(uname -m) : l'archive est prévue pour amd64."

# ───────────────────────────────────────────────────────────────
titre "[1/5] Prérequis système"
BASE=(curl unzip python3 git build-essential pkg-config file ffmpeg vainfo
      python3-gi gir1.2-gtk-3.0)
dispo(){ apt-cache show "$1" >/dev/null 2>&1; }
installe(){ local manq=(); for p in "$@"; do dpkg -s "$p" >/dev/null 2>&1 || manq+=("$p"); done
  if [ ${#manq[@]} -gt 0 ]; then info "apt install ${manq[*]}"; sudo apt-get install -y "${manq[@]}"; fi; }
sudo apt-get update -qq
installe "${BASE[@]}"
if dispo gir1.2-webkit2-4.1; then installe gir1.2-webkit2-4.1; else installe gir1.2-webkit2-4.0; fi
ok "paquets de base (compilation, ffmpeg, VAAPI, fenêtre GTK/WebKit)"

# ───────────────────────────────────────────────────────────────
titre "[2/5] Archive ${ARCHIVE} : détection, extraction, validation"
TROUVE=""
for d in "$HOME/Téléchargements" "$HOME/Downloads" "$HOME/Bureau" "$HOME/Desktop" "$HOME"; do
  [ -f "$d/$ARCHIVE" ] && { TROUVE="$d/$ARCHIVE"; break; }
done
[ -n "$TROUVE" ] || die "$ARCHIVE introuvable (Téléchargements, Downloads, Bureau, Desktop, \$HOME)."
ok "archive : $TROUVE"
# refus des chemins absolus ou remontants
if tar -tzf "$TROUVE" | grep -qE '^/|(^|/)\.\.(/|$)'; then die "archive contient des chemins dangereux."; fi
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
tar -xzf "$TROUVE" -C "$TMP"
RACINE="$TMP"; [ -f "$RACINE/Cargo.toml" ] || RACINE="$(dirname "$(find "$TMP" -maxdepth 2 -name Cargo.toml | head -1)")"
[ -f "$RACINE/Cargo.toml" ] || die "Cargo.toml absent : pas de sources Rust."
mkdir -p "$SRC"; find "$SRC" -mindepth 1 -maxdepth 1 ! -name target -exec rm -rf {} +   # garde target/ : pas de recompilation inutile
cp -a "$RACINE/." "$SRC/"
for f in Cargo.toml Cargo.lock ui/index.html crates; do
  [ -e "$SRC/$f" ] || die "élément attendu absent : $f"; done
ok "sources normalisées dans $SRC"

# binaires attendus = exécutables ELF livrés à la racine de l'archive
ATTENDUS=()
for f in "$SRC"/*; do [ -f "$f" ] && [ -x "$f" ] && file -b "$f" | grep -q '^ELF' && ATTENDUS+=("$(basename "$f")"); done
[ ${#ATTENDUS[@]} -gt 0 ] || ATTENDUS=(nced ncectl nce-sentinel)
ok "binaires attendus après compilation : ${ATTENDUS[*]}"

# dépendances système déduites des crates *-sys de Cargo.lock
CRATES="$(grep -oP '^name = "\K[^"]+' "$SRC/Cargo.lock" | sort -u)"
declare -A CARTE=(
  [x11]="libx11-dev libxext-dev libxrandr-dev libxfixes-dev"
  [x11-dl]="libx11-dev libxext-dev libxrandr-dev libxfixes-dev"
  [xcb]="libxcb1-dev libxcb-shm0-dev libxcb-randr0-dev libxcb-xfixes0-dev"
  [openssl-sys]="libssl-dev"           [libz-sys]="zlib1g-dev"
  [alsa-sys]="libasound2-dev"          [libpulse-sys]="libpulse-dev"
  [libpulse-binding]="libpulse-dev"    [pipewire-sys]="libpipewire-0.3-dev libspa-0.2-dev clang"
  [libspa-sys]="libspa-0.2-dev clang"  [clang-sys]="clang libclang-dev"
  [bindgen]="clang libclang-dev"       [libva-sys]="libva-dev"
  [ffmpeg-sys-next]="libavcodec-dev libavformat-dev libavutil-dev libswscale-dev libavdevice-dev libavfilter-dev clang"
  [dbus]="libdbus-1-dev"               [libudev-sys]="libudev-dev"
  [wayland-sys]="libwayland-dev"       [cmake]="cmake"
)
SYSP=()
for c in "${!CARTE[@]}"; do grep -qx "$c" <<<"$CRATES" && { info "crate $c → ${CARTE[$c]}"; SYSP+=(${CARTE[$c]}); }; done
if [ ${#SYSP[@]} -gt 0 ]; then
  DISP=(); for p in $(printf '%s\n' "${SYSP[@]}" | sort -u); do dispo "$p" && DISP+=("$p"); done
  installe "${DISP[@]}"
fi
ok "dépendances natives : ${#SYSP[@]} paquet(s) requis par Cargo.lock"

# version de Rust exigée (rust-version / edition)
REQ="1.70"
RV="$(grep -rhoP '^\s*rust-version\s*=\s*"\K[0-9.]+' "$SRC" --include=Cargo.toml | sort -V | tail -1 || true)"
grep -rqE '^\s*edition\s*=\s*"2024"' "$SRC" --include=Cargo.toml && REQ="1.85"
[ -n "$RV" ] && REQ="$(printf '%s\n%s\n' "$REQ" "$RV" | sort -V | tail -1)"
ACT="$(rustc --version 2>/dev/null | awk '{print $2}' || true)"
if [ -z "$ACT" ] || [ "$(printf '%s\n%s\n' "$REQ" "$ACT" | sort -V | head -1)" != "$REQ" ]; then
  info "Rust ${ACT:-absent} < $REQ : installation via rustup (dans ~/.cargo, sans sudo)"
  if command -v rustup >/dev/null; then rustup toolchain install stable --profile minimal && rustup default stable
  else curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain stable; fi
  export PATH="$HOME/.cargo/bin:$PATH"; ACT="$(rustc --version | awk '{print $2}')"
fi
ok "Rust $ACT (exigé : ≥ $REQ)"

# ───────────────────────────────────────────────────────────────
titre "[3/5] Compilation locale (cargo build --release)"
mkdir -p "$DATA"; LOGB="$DATA/build.log"
cd "$SRC"
# modules Rust déclarés (mod x;) mais absents de l'archive -> générés par scripts/
python3 - "$SRC" <<'PY'
import os, re, sys, subprocess, glob
src = sys.argv[1]
decl = re.compile(r'^\s*(?:pub(?:\([^)]*\))?\s+)?mod\s+([A-Za-z_]\w*)\s*;', re.M)
manquants = []
for f in glob.glob(os.path.join(src, "crates", "**", "*.rs"), recursive=True):
    if "/target/" in f: continue
    d, b = os.path.dirname(f), os.path.basename(f)
    base = d if b in ("lib.rs", "main.rs", "mod.rs") else os.path.join(d, b[:-3])
    for m in decl.findall(open(f, encoding="utf-8", errors="replace").read()):
        cands = [os.path.join(base, m + ".rs"), os.path.join(base, m, "mod.rs")]
        if not any(os.path.exists(c) for c in cands):
            manquants.append((m, cands[0], f))
if not manquants:
    print("   ✓ aucun module manquant"); sys.exit(0)
gens = sorted(glob.glob(os.path.join(src, "scripts", "*.py")))
for m, cible, parent in manquants:
    rel = os.path.relpath(cible, src)
    print(f"   · manquant : {rel} (déclaré dans {os.path.relpath(parent, src)})")
    cands = [g for g in gens if m in open(g, errors="replace").read() or m.split("x")[0].rstrip("0123456789") in os.path.basename(g)]
    for g in cands:
        gr = os.path.relpath(g, src)
        essais = [["python3", gr], ["python3", gr, rel], ["python3", gr, "-o", rel]]
        for e in essais:
            if os.path.exists(cible): break
            try:
                r = subprocess.run(e, cwd=src, capture_output=True, text=True, timeout=60)
            except subprocess.TimeoutExpired:
                continue
            if not os.path.exists(cible) and r.returncode == 0 and re.search(r'\b(pub|const|static)\b', r.stdout):
                open(cible, "w").write(r.stdout)
            if os.path.exists(cible):
                print(f"   · généré par : {' '.join(e)}")
            elif r.stderr.strip():
                print(f"   · essai {' '.join(e)} : {r.stderr.strip().splitlines()[-1]}")
    if os.path.exists(cible) and os.path.getsize(cible) > 0:
        print(f"   ✓ {rel} attendu : présent | réel : {os.path.getsize(cible)} octets")
    else:
        print(f"   ✗ {rel} attendu : présent | réel : absent")
        for g in cands:
            print(f"\n----- {os.path.relpath(g, src)} -----\n" + open(g).read())
        inst = os.path.join(src, "scripts", "install.sh")
        if os.path.exists(inst):
            print("\n----- scripts/install.sh -----\n" + open(inst).read())
        sys.exit(1)
PY
if ! cargo build --release --workspace --locked 2>&1 | tee "$LOGB"; then
  if grep -q 'lock file' "$LOGB"; then
    info "Cargo.lock à mettre à jour : nouvel essai sans --locked"
    cargo build --release --workspace 2>&1 | tee "$LOGB" || die "compilation échouée (log : $LOGB)"
  else die "compilation échouée (log : $LOGB)"; fi
fi
rm -rf "$OPT"; mkdir -p "$BIN" "$HOME/.local/bin"
for b in "${ATTENDUS[@]}"; do
  f="$SRC/target/release/$b"
  [ -x "$f" ] && file -b "$f" | grep -q '^ELF' || die "attendu : $b compilé | réel : absent de target/release"
  install -m 755 "$f" "$BIN/$b"; ln -sf "$BIN/$b" "$HOME/.local/bin/$b"
  printf '   ✓ %-14s attendu : ELF compilé | réel : %s\n' "$b" "$(du -h "$f" | cut -f1)"
done
cp -a "$SRC/ui" "$SRC/docs" "$SRC/scripts" "$SRC/README.md" "$OPT/" 2>/dev/null || true
ok "installé dans $OPT (liens dans ~/.local/bin)"

# ───────────────────────────────────────────────────────────────
titre "[4/5] Moteur nced : lancement local et vérification"
# commande reprise de systemd/nce.service, binaires remplacés par ceux compilés
PORT="$(grep -oP 'http://127\.0\.0\.1:\K[0-9]+' "$SRC/README.md" | head -1 || true)"; PORT="${PORT:-7860}"
python3 - "$SRC/systemd/nce.service" "$BIN" "$DATA" "$OPT/nce-engine.sh" <<'PY'
import sys, shlex, os, re
unit, bindir, data, out = sys.argv[1:]
cmd, env, wd = [os.path.join(bindir, "nced")], [], data
if os.path.exists(unit):
    for l in open(unit):
        l = l.strip()
        if l.startswith("ExecStart="):
            t = shlex.split(l.split("=",1)[1].lstrip("-@+!"))
            def remap(i, x):
                b = os.path.join(bindir, os.path.basename(x))
                return b if i == 0 or ("/" in x and os.path.exists(b)) else x
            cmd = [remap(i, x) for i, x in enumerate(t)]
        elif l.startswith("Environment="):
            env += shlex.split(l.split("=",1)[1])
        elif l.startswith("WorkingDirectory="):
            d = l.split("=",1)[1]
            if os.path.isdir(d) and os.access(d, os.W_OK): wd = d
with open(out, "w") as f:
    f.write("#!/usr/bin/env bash\n# généré depuis systemd/nce.service\n")
    f.write(f'export PATH="{bindir}:$PATH"\n')
    for e in env: f.write(f"export {shlex.quote(e)}\n")
    f.write(f"cd {shlex.quote(wd)}\nexec {' '.join(shlex.quote(c) for c in cmd)}\n")
print("   · commande :", " ".join(cmd))
PY
chmod +x "$OPT/nce-engine.sh"

cat > "$OPT/nce-1" <<LANCEUR
#!/usr/bin/env bash
# lanceur NCE-1 : démarre nced si besoin, puis ouvre la fenêtre native
URL="http://127.0.0.1:$PORT/"
if ! curl -fs -o /dev/null "\$URL"; then
  nohup "$OPT/nce-engine.sh" >>"$DATA/nced.log" 2>&1 &
  for i in \$(seq 1 40); do curl -fs -o /dev/null "\$URL" && break; sleep 0.5; done
fi
curl -fs -o /dev/null "\$URL" || { notify-send "NCE-1" "nced ne répond pas : voir $DATA/nced.log" 2>/dev/null; exit 1; }
exec python3 "$OPT/nce-fenetre.py" "\$URL"
LANCEUR
chmod +x "$OPT/nce-1"

pgrep -f "$BIN/nced" >/dev/null && pkill -f "$BIN/nced" && sleep 1
nohup "$OPT/nce-engine.sh" >>"$DATA/nced.log" 2>&1 &
REP=""
for i in $(seq 1 40); do
  REP="$(curl -fs "http://127.0.0.1:$PORT/" 2>/dev/null || true)"; [ -n "$REP" ] && break; sleep 0.5
done
if grep -qi '<html' <<<"$REP"; then
  ok "attendu : page HTML sur 127.0.0.1:$PORT | réel : $(wc -c <<<"$REP") octets reçus"
else
  tail -20 "$DATA/nced.log" >&2; die "attendu : page HTML sur le port $PORT | réel : aucune réponse"
fi

# ───────────────────────────────────────────────────────────────
titre "[5/5] Application locale : fenêtre native + menu Linux Mint"
cat > "$OPT/nce-fenetre.py" <<'PY'
#!/usr/bin/env python3
# Fenêtre native GTK + WebKit pour l'interface NCE-1 (aucun navigateur).
import sys, shutil, subprocess, gi
gi.require_version("Gtk", "3.0")
try:
    gi.require_version("WebKit2", "4.1")
except ValueError:
    gi.require_version("WebKit2", "4.0")
from gi.repository import Gtk, WebKit2
url = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:7860/"
win = Gtk.Window(title="NCE-1 — Nexus Capture Engine")
win.set_default_size(1280, 800)
win.set_icon_name("nce-1")
vue = WebKit2.WebView()
vue.get_settings().set_enable_developer_extras(True)
vue.load_uri(url)
win.add(vue)
win.connect("destroy", Gtk.main_quit)   # fermer la fenêtre ne coupe pas l'enregistrement
win.show_all()
Gtk.main()
PY
mkdir -p "$HOME/.local/share/icons/hicolor/scalable/apps" "$APPS"
cat > "$HOME/.local/share/icons/hicolor/scalable/apps/nce-1.svg" <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><rect width="64" height="64" rx="12" fill="#0b0f14"/><circle cx="32" cy="32" r="16" fill="none" stroke="#00e0a4" stroke-width="5"/><circle cx="32" cy="32" r="6" fill="#ff3b3b"/></svg>
SVG
cat > "$APPS/nce-1.desktop" <<DESK
[Desktop Entry]
Type=Application
Name=NCE-1
GenericName=Capture vidéo scellée
Comment=Nexus Capture Engine — capture déterministe et scellée Ed25519
Exec=$OPT/nce-1
Icon=nce-1
Terminal=false
Categories=AudioVideo;Video;Recorder;
Actions=arreter;

[Desktop Action arreter]
Name=Arrêter le moteur nced
Exec=pkill -f $BIN/nced
DESK
update-desktop-database "$APPS" >/dev/null 2>&1 || true
gtk-update-icon-cache -q "$HOME/.local/share/icons/hicolor" 2>/dev/null || true
ok "NCE-1 ajouté au menu (Son et vidéo)"
ok "ligne de commande : ncectl, nced, nce-sentinel dans ~/.local/bin"
echo
exec "$OPT/nce-1"
