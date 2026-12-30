#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

export PATH="$HOME/.blood/bin:$PATH"

MODELS_DIR="${DICTATION_B_MODELS_DIR:-$HOME/Library/Application Support/dictation-b/models}"
VOCAB_DIR="$HOME/.config/dictation-b"
VOCAB_FILE="$VOCAB_DIR/vocab.txt"

AUTO_YES=0
MODELS_CHOICE=""
NO_LAUNCH=0
SKIP_SETUP=0

usage() {
    cat <<'EOF'
Uso: ./scripts/install.sh [opções]

Instalador guiado do dictation-b para macOS (Apple Silicon).
Explica os motores de voz (TinyASR e Whisper Turbo Metal), baixa os modelos escolhidos,
configura o vocabulário opcional, compila/assina o app e instala em /Applications/DictationB.app.

Opções:
  --models <both|tinyasr>  Define os modelos sem perguntar (both = TinyASR + Whisper; tinyasr = só TinyASR)
  --skip-setup             Pula ./scripts/setup.sh (reaproveita bibliotecas e modelos já instalados)
  --no-launch              Instala em /Applications/DictationB.app sem abrir o app ao final
  -y, --yes                Modo não interativo (aceita padrões recomendados)
  -h, --help               Mostra esta ajuda
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --models)
            if [ "$#" -lt 2 ]; then
                echo "Erro: --models requer um valor (both ou tinyasr)." >&2
                exit 1
            fi
            MODELS_CHOICE="$2"
            shift 2
            ;;
        --models=*)
            MODELS_CHOICE="${1#--models=}"
            shift
            ;;
        --skip-setup)
            SKIP_SETUP=1
            shift
            ;;
        --no-launch)
            NO_LAUNCH=1
            shift
            ;;
        -y|--yes)
            AUTO_YES=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Opção desconhecida: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [ -n "$MODELS_CHOICE" ] && [ "$MODELS_CHOICE" != "both" ] && [ "$MODELS_CHOICE" != "tinyasr" ]; then
    echo "Erro: valor inválido para --models: '$MODELS_CHOICE' (use both ou tinyasr)." >&2
    exit 1
fi

IS_TTY=0
if [ -t 0 ] && [ -t 1 ] && [ "$AUTO_YES" -eq 0 ]; then
    IS_TTY=1
fi

# Styling (disabled when NO_COLOR is set or stdout is not a TTY)
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    C_RED=$'\033[38;2;220;31;58m'
    C_BOLD=$'\033[1m'
    C_DIM=$'\033[2m'
    C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'
    C_RESET=$'\033[0m'
else
    C_RED=""
    C_BOLD=""
    C_DIM=""
    C_GREEN=""
    C_YELLOW=""
    C_RESET=""
fi

hr() {
    printf "%s------------------------------------------------------------------------%s\n" "$C_DIM" "$C_RESET"
}

step() {
    printf "\n%s[%s]%s %s%s%s\n" "$C_RED" "$1" "$C_RESET" "$C_BOLD" "$2" "$C_RESET"
    hr
}

ok() {
    printf "  %s[OK]%s %s\n" "$C_GREEN" "$C_RESET" "$1"
}

warn() {
    printf "  %s[AVISO]%s %s\n" "$C_YELLOW" "$C_RESET" "$1"
}

err() {
    printf "  %s[FALTA]%s %s\n" "$C_RED" "$C_RESET" "$1" >&2
}

printf "\n%s%s  dictation-b%s — Instalador Guiado (macOS Apple Silicon)\n" "$C_RED" "$C_BOLD" "$C_RESET"
printf "  %sDitado offline em português do Brasil escrito em Blood + TinyASR / Whisper Metal%s\n" "$C_DIM" "$C_RESET"
hr

# ==============================================================================
# Passo 1/5 — Verificação do ambiente
# ==============================================================================
step "1/5" "Verificando requisitos do sistema"

MISSING=0

if [ "$(uname -s)" != "Darwin" ]; then
    err "Este app é exclusivo para macOS (detectado: $(uname -s))."
    MISSING=1
else
    MACOS_VER="$(sw_vers -productVersion 2>/dev/null || echo "desconhecido")"
    MACOS_MAJOR="${MACOS_VER%%.*}"
    if [ "$(uname -m)" != "arm64" ]; then
        err "Requer Apple Silicon (arm64); arquitetura detectada: $(uname -m)."
        MISSING=1
    else
        ok "macOS $MACOS_VER (Apple Silicon arm64)"
        if [ "$MACOS_MAJOR" -lt 15 ] 2>/dev/null; then
            warn "Recomendado macOS 15+ (detectado $MACOS_VER)."
        fi
    fi
fi

check_cmd() {
    local cmd="$1"
    local label="$2"
    local hint="$3"
    if command -v "$cmd" >/dev/null 2>&1; then
        ok "$label ($(command -v "$cmd"))"
    else
        err "$label não encontrado. Instale com: $hint"
        MISSING=1
    fi
}

check_cmd "blood"    "Blood toolchain"         "https://blood-lang.org (adicione ~/.blood/bin ao PATH)"
check_cmd "clang"    "Xcode Command Line Tools" "xcode-select --install"
check_cmd "cmake"    "CMake"                   "brew install cmake"
check_cmd "cargo"    "Rust / Cargo"            "https://rustup.rs"
check_cmd "curl"     "curl"                    "xcode-select --install"
check_cmd "libtool"  "libtool"                 "xcode-select --install"
check_cmd "iconutil" "iconutil"                "xcode-select --install"

if [ "$MISSING" -ne 0 ]; then
    printf "\n%sCorrija os itens marcados acima e rode ./scripts/install.sh novamente.%s\n" "$C_RED" "$C_RESET" >&2
    exit 1
fi

# ==============================================================================
# Passo 2/5 — Escolha dos modelos de voz
# ==============================================================================
step "2/5" "Escolha dos modelos de voz (100% offline)"

cat <<EOF
O dictation-b suporta dois motores locais e carrega ${C_BOLD}apenas um por vez${C_RESET} na RAM.
Você pode alternar entre eles ao vivo pela barra de menus (${C_BOLD}Motor → TinyASR / Whisper Turbo${C_RESET}):

  ${C_BOLD}1) TinyASR${C_RESET} (INT4 Zipformer · CPU/NEON + Apple GCD) — ${C_GREEN}padrão ultraleve${C_RESET}
     • Tamanho: ~37 MiB no disco (~112 MB RAM)
     • Velocidade: ~85 ms (~90x tempo real), em streaming contínuo enquanto você fala
     • Quando usar: é menor, muito mais rápido e ${C_BOLD}excelente falando somente em português${C_RESET}.
     • Ponto de atenção: pode se perder em palavras em inglês misturadas com português
       (ex.: "pull request", "merge", "branch", "deploy").

  ${C_BOLD}2) Whisper large-v3-turbo Q5_0${C_RESET} (whisper.cpp · GPU Apple Metal) — ${C_YELLOW}máxima qualidade${C_RESET}
     • Tamanho: ~547 MiB no disco (~809 MB RAM)
     • Velocidade: um pouco mais demorado (~1,3 s para ~7,6 s de fala / ~5,7x tempo real;
       a 1ª execução compila o cache de shaders Metal em ~5 s)
     • Quando usar: entrega ${C_BOLD}qualidade um pouco melhor${C_RESET} e entende muito melhor frases que
       misturam ${C_BOLD}português com termos técnicos em inglês${C_RESET}.
EOF

if [ "$SKIP_SETUP" -eq 1 ]; then
    warn "Modo --skip-setup ativo: mantendo bibliotecas e modelos já presentes em $MODELS_DIR."
elif [ -n "$MODELS_CHOICE" ]; then
    ok "Modelos selecionados via flag: $MODELS_CHOICE"
elif [ "$IS_TTY" -eq 1 ]; then
    printf "\nQuais modelos você deseja baixar agora?\n"
    printf "  %s[1]%s Ambos — TinyASR + Whisper Turbo %s(Recomendado, ~584 MiB)%s\n" "$C_BOLD" "$C_RESET" "$C_GREEN" "$C_RESET"
    printf "  %s[2]%s Somente TinyASR — menor, mais rápido e foco em português puro %s(~37 MiB)%s\n" "$C_BOLD" "$C_RESET" "$C_DIM" "$C_RESET"
    while true; do
        printf "\nEscolha [1/2] (padrão: 1): "
        read -r choice
        case "${choice:-1}" in
            1)
                MODELS_CHOICE="both"
                break
                ;;
            2)
                MODELS_CHOICE="tinyasr"
                break
                ;;
            *)
                warn "Opção inválida. Digite 1 ou 2."
                ;;
        esac
    done
else
    MODELS_CHOICE="both"
    ok "Modo não interativo: selecionando 'both' (TinyASR + Whisper Turbo)."
fi

# ==============================================================================
# Passo 3/5 — Vocabulário personalizado (opcional)
# ==============================================================================
step "3/5" "Vocabulário personalizado (termos técnicos e nomes próprios)"

printf "O arquivo %s~/.config/dictation-b/vocab.txt%s fica fora do repositório Git e ajuda\n" "$C_BOLD" "$C_RESET"
printf "os dois motores a acertarem termos técnicos, nomes de projetos e palavras em inglês.\n\n"

if [ -f "$VOCAB_FILE" ]; then
    ok "Vocabulário pessoal já existe e será preservado: $VOCAB_FILE"
else
    CREATE_VOCAB=0
    if [ "$IS_TTY" -eq 1 ]; then
        printf "Deseja criar %s a partir do modelo vocab.example.txt agora? [S/n]: " "$VOCAB_FILE"
        read -r vocab_ans
        vocab_ans_lc="$(printf "%s" "${vocab_ans:-s}" | tr '[:upper:]' '[:lower:]')"
        case "$vocab_ans_lc" in
            ""|s|sim|y|yes) CREATE_VOCAB=1 ;;
            *) CREATE_VOCAB=0 ;;
        esac
    else
        CREATE_VOCAB=1
    fi

    if [ "$CREATE_VOCAB" -eq 1 ]; then
        mkdir -p "$VOCAB_DIR"
        cp "$ROOT_DIR/vocab.example.txt" "$VOCAB_FILE"
        ok "Vocabulário inicial criado em $VOCAB_FILE (edite quando quiser com seus termos)."
    else
        warn "Vocabulário pulado. Você pode criar depois copiando vocab.example.txt para $VOCAB_FILE."
    fi
fi

# ==============================================================================
# Passo 4/5 — Compilação, empacotamento e instalação
# ==============================================================================
step "4/5" "Preparando motores, compilando e instalando /Applications/DictationB.app"

if [ "$SKIP_SETUP" -eq 0 ]; then
    "$ROOT_DIR/scripts/setup.sh" --models "$MODELS_CHOICE"
elif [ ! -f "$ROOT_DIR/vendor/lib/libtinyasr.a" ] || [ ! -f "$ROOT_DIR/vendor/lib/libwhisper_all.a" ]; then
    warn "Bibliotecas nativas ausentes em vendor/lib; executando setup.sh automaticamente."
    "$ROOT_DIR/scripts/setup.sh" --models "${MODELS_CHOICE:-both}"
fi

"$ROOT_DIR/scripts/bundle.sh"

pkill -x dictation-b 2>/dev/null || true
sleep 0.2
rm -rf /Applications/DictationB.app
cp -R "$ROOT_DIR/dist/DictationB.app" /Applications/DictationB.app
ok "Instalado em /Applications/DictationB.app"

if [ "$NO_LAUNCH" -eq 0 ]; then
    open /Applications/DictationB.app
    ok "DictationB.app iniciado na barra de menus (ícone da gota do Blood)."
else
    warn "Abertura automática pulada (--no-launch). Abra manualmente com: open /Applications/DictationB.app"
fi

# ==============================================================================
# Passo 5/5 — Permissões do macOS e guia rápido de uso
# ==============================================================================
step "5/5" "Permissões do macOS e como usar"

cat <<EOF
${C_BOLD}1. Permissões necessárias:${C_RESET}
   • ${C_BOLD}Microfone:${C_RESET} o macOS vai pedir permissão automaticamente na 1ª vez que você ditar.
   • ${C_BOLD}Acessibilidade:${C_RESET} necessária para o atalho global (${C_BOLD}Option Direito ⌥${C_RESET}) e para
     inserir o texto direto onde o cursor está piscando (sem usar clipboard).
     Caminho: ${C_BOLD}Ajustes do Sistema → Privacidade e Segurança → Acessibilidade → DictationB${C_RESET}
     ${C_DIM}(Se já havia uma versão antiga lá, remova e adicione novamente. O app detecta a
     permissão automaticamente em ~0,5 s, sem precisar reiniciar.)${C_RESET}

${C_BOLD}2. Como ditar:${C_RESET}
   • Segure ${C_BOLD}Option Direito (⌥)${C_RESET} — a gota vermelha do Blood aparece pulsando no cursor.
   • Fale normalmente e ${C_BOLD}solte a tecla${C_RESET} para o texto ser inserido direto no cursor
     (se o app focado bloquear inserção direta, o texto cai automaticamente no clipboard).

${C_BOLD}3. Como trocar de motor:${C_RESET}
   • Clique na gota na barra de menus → ${C_BOLD}Motor → TinyASR${C_RESET} ou ${C_BOLD}Whisper Turbo (Metal)${C_RESET}.
EOF

if [ "$MODELS_CHOICE" = "tinyasr" ]; then
    printf "   %sDica:%s você instalou apenas o TinyASR. Quando quiser adicionar o Whisper Turbo,\n" "$C_YELLOW" "$C_RESET"
    printf "   basta rodar: %s./scripts/setup.sh --models whisper --models-only%s\n" "$C_BOLD" "$C_RESET"
fi

if [ "$IS_TTY" -eq 1 ]; then
    printf "\nDeseja abrir agora o painel de Acessibilidade nos Ajustes do Sistema? [S/n]: "
    read -r open_ax
    open_ax_lc="$(printf "%s" "${open_ax:-s}" | tr '[:upper:]' '[:lower:]')"
    case "$open_ax_lc" in
        ""|s|sim|y|yes)
            open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" || true
            ok "Painel de Acessibilidade aberto."
            ;;
        *) ;;
    esac
fi

printf "\n%s%sInstalação concluída! Bom ditado.%s\n\n" "$C_GREEN" "$C_BOLD" "$C_RESET"
