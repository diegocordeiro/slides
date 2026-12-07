#!/bin/bash
# Diego Cast – projeta a tela do Mac no Fire TV.
#
#   ./projetar.sh                          acha o Fire TV na rede sozinho
#   ./projetar.sh 192.168.1.22             usa este IP
#   ./projetar.sh --parear                 pareia este Mac com a TV (uma vez; código mostrado na TV)
#   ./projetar.sh --rede "NOME"            conecta o Mac a uma rede (ex.: hotspot do celular) e projeta
#   ./projetar.sh --help                   mostra todas as opções
#   ./projetar.sh --teste                  grava 4s da tela num vídeo para conferir a captura
#
# Opções:
#   --tela 2                      usa a TV como monitor estendido (cria uma tela virtual
#                                 se o Mac não tiver um segundo monitor ligado)
#   --qualidade normal|alta|slides|leve  (padrão: normal = 1080p 60fps)
#   --sem-controle                não usa o controle do Fire TV para passar slides
#
# Ctrl+C encerra.

VPORT=7000; CPORT=7002
CONF="$HOME/.diegocast"; [ -f "$CONF" ] || { [ -f "$HOME/.lumencast" ] && cp "$HOME/.lumencast" "$CONF"; }
DIR="$(cd "$(dirname "$0")" && pwd)"
SRC="$DIR/diegocap.swift"; BIN="$DIR/.bin/diegocap"
CODEC=hevc; TELA=1; QUAL=normal; CONTROLE=1; IP=""; SSID=""; SENHA=""; TESTE=0; MODO=projetar; ABRIR=""; TITULO="Aula"; APARELHO=""; NOME=""; TAMANHO=""; TIPO="tv"; MONITOR=""; TEXTO=mac

ok()   { printf "\033[32m✔\033[0m %s\n" "$1"; }
info() { printf "\033[36m→\033[0m %s\n" "$1"; }
aviso(){ printf "\033[33m!\033[0m %s\n" "$1"; }
erro() { printf "\033[31m✘ %s\033[0m\n" "$1"; limpar; exit 1; }

mostrar_ajuda() {
  cat <<'AJUDA'

  Diego Cast · projeta a tela do Mac no Fire TV

  USO
    ./projetar.sh [IP] [opções]

  SEGURANÇA (faça uma vez)
    --parear                pareia este Mac com a TV: na TV, Diego Cast → "Parear um Mac";
                            digite o código mostrado. Fica guardado no Chaveiro do Mac.
    --esquecer-pareamento   apaga o código deste Mac (para parear de novo)
    --desligar-adb          desliga a depuração ADB da TV (feche a porta quando não for instalar nada)
    Vídeo e controle vão cifrados (AES-256-GCM); o Mac só transmite para a TV pareada.

  AULAS DO SITE (sem projetar o Mac: a própria TV abre a aula)
    --abrir aulas/aula01.html [--titulo "Aula 1"]
                            manda a TV abrir uma aula de diegocordeiro.github.io/slides.
                            Endereço relativo ao site ou completo. ◀ ▶ do controle passam os slides.

  ONDE PROJETAR
    (sem nada)              acha o Fire TV na rede sozinho (abre o app na TV pelo ADB)
    --aparelho "NOME"       escolhe o aparelho pelo nome quando há mais de um (TV, Galaxy Z Fold…)
    --listar                mostra os aparelhos com o Diego Cast aberto na rede
                            Celular/tablet: instale o mesmo DiegoCast.apk e abra o app. Com --tela 2
                            ele vira um monitor estendido do tamanho exato da tela dele (Retina), e
                            tocar na imagem controla o mouse do Mac: tocar = clique, arrastar,
                            segurar = clique direito, dois dedos = rolar. Voltar mostra o painel.
    --texto mac|maior|espaco|nativo
                            tamanho do texto no celular/tablet como monitor (padrão: mac = igual ao Mac;
                            nativo = pixel a pixel, letra menor). Também em Ajustes → Telas.
    192.168.1.22            usa este IP direto
    --rede "NOME"           conecta o Mac a uma rede Wi‑Fi antes (ex.: hotspot do celular
                            com dados desligados, para projetar sem internet) e acha a TV nela.
                            A senha é pedida uma vez e fica no Chaveiro do Mac.
                            Ao sair (Ctrl+C), o Mac volta para a rede de sempre.

  O QUE PROJETAR
    --tela 1                espelha a tela do Mac (padrão)
    --tela 2                TV como MONITOR ESTENDIDO: cria a tela virtual "Diego Cast (TV)".
                            Keynote: Ajustes → Apresentação → monitor "Diego Cast (TV)"
                            PowerPoint: Apresentação de Slides → Modo do Apresentador

  QUALIDADE  (--qualidade ...)
    normal                  1080p · até 60 fps · 9 Mbit/s   (padrão, fluido)
    alta                    1080p · até 60 fps · 14 Mbit/s  (Wi‑Fi 5 GHz bom)
    slides                  1080p · até 30 fps · 6 Mbit/s   (texto nítido, economiza rede)
    leve                    720p  · até 30 fps · 4 Mbit/s   (Wi‑Fi fraco / hotspot do celular)

  CODEC  (--codec ...)
    hevc                    H.265: texto mais nítido com menos dados (padrão)
    h264                    H.264: compatibilidade máxima. Se a TV não decodificar HEVC,
                            o Diego Cast volta para H.264 sozinho.

  OUTRAS
    --sem-controle          não usa o controle do Fire TV para passar slides
    --teste                 grava 4s da tela e abre o vídeo (confere a captura, sem a TV)
    -h, --help, ajuda       mostra esta ajuda

  CONTROLE DO FIRE TV DURANTE A PROJEÇÃO
    ▶ / OK / ⏩              próximo slide          ◀ / ⏪      slide anterior
    ▲ ▼                     setas cima/baixo       ⏯          espaço (play/pausa)
    ☰                       mostra/esconde a tela de informações
    Voltar                  sai do app na TV

  EXEMPLOS
    ./projetar.sh
    ./projetar.sh --tela 2 --qualidade slides
    ./projetar.sh --parear
    ./projetar.sh --rede "iPhone do Diego" --qualidade leve
    ./projetar.sh 192.168.1.22 --sem-controle

  OUTROS COMANDOS
    ./instalar-cast.sh [IP]   instala/atualiza o app Diego Cast na TV

  PRIMEIRA VEZ NO MAC
    Ajustes do Sistema → Privacidade e Segurança: libere o seu terminal em
    "Gravação de Tela" (captura) e "Acessibilidade" (passar slides pelo controle).
    Depois pareie com a TV: ./projetar.sh --parear

AJUDA
}

while [ $# -gt 0 ]; do
  case "$1" in
    --rede)
      SSID="$2"; shift 2
      # compatibilidade: --rede NOME SENHA (a senha fica visível na lista de processos; prefira sem)
      if [ $# -gt 0 ] && [ "${1#-}" = "$1" ] && ! printf '%s' "$1" | grep -Eq '^[0-9.]+$'; then SENHA="$1"; shift; fi ;;
    --parear) MODO=parear; shift ;;
    --esquecer-pareamento) MODO=esquecer; shift ;;
    --desligar-adb) MODO=adb; shift ;;
    --abrir) MODO=abrir; ABRIR="$2"; shift 2 ;;
    --aparelho) APARELHO="$2"; shift 2 ;;
    --listar) MODO=listar; shift ;;
    --texto) TEXTO="$2"; shift 2 ;;
    --titulo) TITULO="$2"; shift 2 ;;
    --tela) TELA="$2"; shift 2 ;;
    --codec) CODEC="$2"; shift 2 ;;
    --qualidade) QUAL="$2"; shift 2 ;;
    --sem-controle) CONTROLE=0; shift ;;
    --teste) TESTE=1; shift ;;
    -h|--help|ajuda|help) mostrar_ajuda; exit 0 ;;
    --*) printf "\033[31m✘ Opção desconhecida: %s\033[0m\n" "$1"; mostrar_ajuda; exit 1 ;;
    *) IP="$1"; shift ;;
  esac
done

case "$QUAL" in
  alta)  W=1920; H=1080; FPS=60; BR=14000000 ;;   # 60 fps, nitidez máxima (Wi‑Fi 5 GHz)
  leve)  W=1280; H=720;  FPS=30; BR=4000000  ;;   # Wi‑Fi fraco ou hotspot do celular
  slides) W=1920; H=1080; FPS=30; BR=6000000 ;;   # texto nítido, economiza rede
  *)     W=1920; H=1080; FPS=60; BR=9000000  ;;   # padrão: 60 fps, fluido
esac

# Chaveiro do macOS: segredos nunca vão para a linha de comando (onde "ps" mostraria)
kc_get() { security find-generic-password -s "$1" -a "$2" -w 2>/dev/null; }
kc_put() {  # serviço conta segredo rótulo
  local v; v=$(printf '%s' "$3" | sed 's/[\\"]/\\&/g')
  printf 'add-generic-password -U -s "%s" -a "%s" -l "%s" -w "%s"\n' "$1" "$2" "$4" "$v" | security -i >/dev/null 2>&1
}

CODIGO=""
if [ "$MODO" = "parear" ] && [ ! -t 0 ]; then IFS= read -r CODIGO; fi
if [ -n "$SSID" ] && [ -z "$SENHA" ] && [ ! -t 0 ]; then IFS= read -r SENHA_STDIN; fi

if [ "$MODO" = "esquecer" ]; then
  while security delete-generic-password -s DiegoCast >/dev/null 2>&1; do :; done
  printf "\033[32m✔\033[0m %s\n" "Pareamento apagado deste Mac. Para projetar de novo: ./projetar.sh --parear"
  exit 0
fi
CHAVE=$(kc_get DiegoCast tv)

PY=""
python3 -c 1 >/dev/null 2>&1 && PY=python3

# ---------------------------------------------------------------- achar aparelhos na rede
descobrir() {
  [ -n "$PY" ] || return
  $PY - "$1" <<'EOF'
# Escuta os anúncios por alguns segundos e lista cada aparelho uma vez: IP|nome|LxA|tipo
import socket, sys, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
try: s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
except Exception: pass
s.bind(("", 7001))
fim = time.time() + float(sys.argv[1]); vistos = {}
while time.time() < fim:
    s.settimeout(max(0.05, fim - time.time()))
    try: d, a = s.recvfrom(512)
    except Exception: break
    p = d.decode("utf-8", "ignore").split("|")
    if p[0] not in ("DIEGOCAST", "LUMENCAST") or a[0] in vistos: continue
    vistos[a[0]] = "|".join([a[0], p[1] if len(p) > 1 else "TV", p[3] if len(p) > 3 else "", p[4] if len(p) > 4 else "tv", p[5] if len(p) > 5 else ""])
    if len(sys.argv) > 2 and sys.argv[2] == "1": break          # basta o primeiro
for v in vistos.values(): print(v)
EOF
}

if [ "$MODO" = "listar" ]; then
  descobrir 2.5
  exit 0
fi

WIFI=$(networksetup -listallhardwareports 2>/dev/null | awk '/Wi-Fi|AirPort/{getline; print $2; exit}')
CTRL_PID=""; CAF_PID=""; CAP_PID=""; PAROU=0; NA_REDE_DIRETA=0

limpar() {
  [ -n "$CAP_PID" ] && kill "$CAP_PID" 2>/dev/null
  [ -n "$CTRL_PID" ] && kill "$CTRL_PID" 2>/dev/null
  [ -n "$CAF_PID" ] && kill "$CAF_PID" 2>/dev/null
  if [ "$NA_REDE_DIRETA" = "1" ] && [ -n "$WIFI" ]; then
    info "Voltando para a sua rede Wi‑Fi de sempre..."
    networksetup -removepreferredwirelessnetwork "$WIFI" "$SSID" >/dev/null 2>&1
    networksetup -setairportpower "$WIFI" off; sleep 1; networksetup -setairportpower "$WIFI" on
  fi
}
trap 'PAROU=1; echo; limpar; ok "Projeção encerrada."; exit 0' INT TERM

# ---------------------------------------------------------------- capturador (ScreenCaptureKit)
if [ ! -x "$BIN" ] || [ "$SRC" -nt "$BIN" ] || [ "$DIR/vdisplay.h" -nt "$BIN" ]; then
  if ! xcrun --find swiftc >/dev/null 2>&1; then
    aviso "Preciso das Ferramentas de Linha de Comando da Apple (só uma vez)."
    xcode-select --install 2>/dev/null
    erro "Conclua a instalação que abriu na tela e rode ./projetar.sh de novo."
  fi
  info "Compilando o capturador de tela (só na primeira vez, ~30s)..."
  mkdir -p "$DIR/.bin"
  HDR="$DIR/vdisplay.h"
  xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos13.0" -parse-as-library -import-objc-header "$HDR" -o "$BIN" "$SRC" \
      2>"$DIR/.diegocap-erros.txt" \
    || xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos13.0" -parse-as-library -import-objc-header "$HDR" \
      -Xlinker -undefined -Xlinker dynamic_lookup -o "$BIN" "$SRC" 2>>"$DIR/.diegocap-erros.txt" \
    || { cat "$DIR/.diegocap-erros.txt"; erro "Falha ao compilar o capturador (mande o erro acima)"; }
  ok "Capturador pronto"
fi

capturar() {  # argumentos extras vão para o diegocap
  printf '%s\n' "$CHAVE" | "$BIN" --display "$TELA" --width "$W" --height "$H" --fps "$FPS" --bitrate "$BR" --codec "$CODEC" "$@" --key-stdin &
  CAP_PID=$!
  wait $CAP_PID
  local rc=$?
  CAP_PID=""
  return $rc
}

permissao() {
  echo
  aviso "O macOS bloqueou a Gravação de Tela."
  echo "   Ajustes do Sistema → Privacidade e Segurança → Gravação de Tela e Áudio do Sistema:"
  echo "   ative o seu app de terminal, feche-o com Cmd+Q, abra de novo e rode o comando outra vez."
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture" 2>/dev/null
}

# ---------------------------------------------------------------- modo teste (não precisa da TV)
if [ "$TESTE" = "1" ]; then
  info "Gravando 4s da tela $TELA..."
  capturar --out /tmp/diegocast-teste.raw --seconds 4 --verbose
  RC=$?
  echo
  [ "$RC" = "3" ] && { permissao; exit 1; }
  [ "$RC" = "4" ] && erro "Essa tela não existe (veja quantas há com: $BIN --list)"
  [ "$RC" = "0" ] || erro "A captura falhou (código $RC). Mande as linhas que começam com · acima."
  if command -v ffmpeg >/dev/null 2>&1; then
    FMT=hevc; [ "$CODEC" = "h264" ] && FMT=h264
    ffmpeg -loglevel error -y -f $FMT -i /tmp/diegocast-teste.raw -c copy -tag:v hvc1 /tmp/diegocast-teste.mp4 2>/dev/null \
      || ffmpeg -loglevel error -y -f $FMT -i /tmp/diegocast-teste.raw -c copy /tmp/diegocast-teste.mp4 \
      && { ok "Captura funcionando. Abrindo o vídeo gravado..."; open /tmp/diegocast-teste.mp4; }
  else
    ok "Captura funcionando ($(du -h /tmp/diegocast-teste.raw | cut -f1) gravados)"
  fi
  exit 0
fi

# ---------------------------------------------------------------- rede escolhida
if [ -n "$SSID" ]; then
  [ -n "$WIFI" ] || erro "Não achei a placa Wi‑Fi do Mac"
  [ -n "$SENHA" ] && aviso "Senha passada na linha de comando: da próxima vez use só --rede \"$SSID\" (fica no Chaveiro)."
  [ -z "$SENHA" ] && [ -n "$SENHA_STDIN" ] && SENHA="$SENHA_STDIN"     # digitada agora no app tem prioridade
  [ -z "$SENHA" ] && SENHA=$(kc_get DiegoCast-wifi "$SSID")
  if [ -z "$SENHA" ]; then
    if [ -n "$SENHA_STDIN" ]; then SENHA="$SENHA_STDIN"
    elif [ -t 0 ]; then read -r -s -p "Senha da rede \"$SSID\": " SENHA; echo; fi
  fi
  info "Conectando o Mac à rede \"$SSID\"..."
  networksetup -setairportpower "$WIFI" on
  SAIDA=$(networksetup -setairportnetwork "$WIFI" "$SSID" "$SENHA" 2>&1)
  [ -n "$SAIDA" ] && aviso "$SAIDA"
  NA_REDE_DIRETA=1
  for i in $(seq 1 25); do
    MEU_IP=$(ipconfig getifaddr "$WIFI" 2>/dev/null)
    GW=$(ipconfig getoption "$WIFI" router 2>/dev/null)
    [ -n "$MEU_IP" ] && [ -n "$GW" ] && break
    sleep 1
  done
  [ -n "$MEU_IP" ] || erro "Não consegui entrar na rede \"$SSID\". Confira nome e senha."
  ok "Mac conectado à rede \"$SSID\" ($MEU_IP). O Fire TV precisa estar nesta mesma rede."
  [ -n "$SENHA" ] && kc_put DiegoCast-wifi "$SSID" "$SENHA" "Diego Cast – Wi‑Fi $SSID"
fi

# ---------------------------------------------------------------- achar o Fire TV

abrir_app_via_adb() {
  command -v adb >/dev/null 2>&1 || return
  perl -e 'alarm 5; exec @ARGV' adb connect "$1:5555" </dev/null >/dev/null 2>&1
  perl -e 'alarm 5; exec @ARGV' adb -s "$1:5555" shell am start -n dev.diego.cast/.CastActivity </dev/null >/dev/null 2>&1
}

usar_linha() {  # IP|nome|LxA|tipo
  IP="${1%%|*}"; local r="${1#*|}"
  NOME="${r%%|*}"; r="${r#*|}"; TAMANHO="${r%%|*}"; r="${r#*|}"
  TIPO="${r%%|*}"; MONITOR=""; [ "$r" != "$TIPO" ] && MONITOR="${r#*|}"
  [ -n "$TIPO" ] || TIPO=tv
}

SALVO=""; [ -f "$CONF" ] && SALVO=$(cat "$CONF")
if [ -z "$IP" ]; then
  if [ -z "$APARELHO" ] && [ -n "$SALVO" ] && [ -z "$SSID" ]; then info "Abrindo o Diego Cast na TV..."; abrir_app_via_adb "$SALVO"; fi
  info "Procurando o Diego Cast na rede..."
  LISTA=$(descobrir 3)
  ESCOLHA=""
  if [ -n "$APARELHO" ]; then
    ESCOLHA=$(printf '%s\n' "$LISTA" | awk -F'|' -v n="$APARELHO" 'index(tolower($2), tolower(n)) {print; exit}')
    [ -n "$ESCOLHA" ] || erro "Não encontrei \"$APARELHO\" na rede. Abra o Diego Cast nele. Aparelhos vistos: $(printf '%s\n' "$LISTA" | cut -d'|' -f2 | paste -sd, -)"
  else
    [ -n "$SALVO" ] && ESCOLHA=$(printf '%s\n' "$LISTA" | awk -F'|' -v ip="$SALVO" '$1 == ip {print; exit}')
    [ -n "$ESCOLHA" ] || ESCOLHA=$(printf '%s\n' "$LISTA" | awk -F'|' '$4 == "tv" {print; exit}')
    [ -n "$ESCOLHA" ] || ESCOLHA=$(printf '%s\n' "$LISTA" | head -1)
  fi
  if [ -n "$ESCOLHA" ]; then
    usar_linha "$ESCOLHA"
    ok "Encontrado: $NOME ($IP)"
    N=$(printf '%s\n' "$LISTA" | grep -c '|')
    [ "$N" -gt 1 ] && echo "   Há $N aparelhos na rede; para escolher outro: --aparelho \"NOME\" (veja com --listar)"
  elif [ -n "$SALVO" ]; then
    IP="$SALVO"; aviso "Não respondeu ao anúncio; tentando o último IP usado ($IP)"
  else
    erro "Não encontrei o Diego Cast na rede. Abra o app no aparelho e rode: ./projetar.sh IP_DO_APARELHO"
  fi
else
  abrir_app_via_adb "$IP"
  R=$(descobrir 2.5 | awk -F'|' -v ip="$IP" '$1 == ip {print; exit}')
  [ -n "$R" ] && usar_linha "$R"
fi
echo "$IP" > "$CONF"

# Cada aparelho tem o seu pareamento (código próprio); o antigo, sem nome, vale para a TV
CHAVE=""
[ -n "$NOME" ] && CHAVE=$(kc_get DiegoCast "aparelho:$NOME")
[ -n "$CHAVE" ] || CHAVE=$(kc_get DiegoCast tv)
if [ "$MODO" = "projetar" ] && [ -z "$CHAVE" ]; then
  erro "Este Mac ainda não foi pareado com ${NOME:-a TV}. No aparelho: Diego Cast → \"Parear um Mac\". Depois: ./projetar.sh --parear"
fi

# Celular/tablet: monitor estendido do tamanho exato da tela, em modo Retina
EXTRA_CAP=()
if [ "$TIPO" = "toque" ]; then
  ajustar_tamanho() {
    local w="${TAMANHO%x*}" h="${TAMANHO#*x}"
    case "$w$h" in ''|*[!0-9]*) return ;; esac
    local m=$(( w > h ? w : h ))
    if [ "$m" -gt 2560 ]; then w=$(( w * 2560 / m )); h=$(( h * 2560 / m )); fi
    W=$(( w / 2 * 2 )); H=$(( h / 2 * 2 ))
    BR=$(( BR * (W * H / 1000) / 2073 )); [ "$BR" -gt 25000000 ] && BR=25000000
  }
  if [ "$TELA" = "2" ] && [ -n "$MONITOR" ]; then
    # Monitor Retina no tamanho da tela interna (Fold aberto), texto do tamanho escolhido
    EXTRA_CAP=(--hidpi --panel "$MONITOR" --texto "$TEXTO" --device-size "$TAMANHO" --screen-name "Diego Cast ($NOME)")
  elif [ "$TELA" = "2" ]; then
    ajustar_tamanho
    EXTRA_CAP=(--hidpi --device-size "$TAMANHO" --screen-name "Diego Cast ($NOME)")
  else
    EXTRA_CAP=(--fit-aspect --device-size "$TAMANHO")
  fi
fi

if [ "$MODO" = "adb" ]; then
  command -v adb >/dev/null 2>&1 || erro "adb não encontrado (brew install android-platform-tools)"
  perl -e 'alarm 6; exec @ARGV' adb connect "$IP:5555" </dev/null >/dev/null 2>&1
  if perl -e 'alarm 8; exec @ARGV' adb -s "$IP:5555" shell settings put global adb_enabled 0 </dev/null >/dev/null 2>&1; then
    ok "Depuração ADB desligada na TV (porta 5555 fechada)."
    echo "   Para instalar ou atualizar de novo: Configurações → Meu Fire TV → Opções do desenvolvedor → Depuração ADB."
    exit 0
  fi
  erro "Não consegui falar com a TV pelo ADB (já está desligado?)"
fi

info "Verificando se o Diego Cast está aberto na TV..."
for i in $(seq 1 10); do nc -z -G 2 "$IP" $VPORT >/dev/null 2>&1 && break; sleep 1; done
nc -z -G 2 "$IP" $VPORT >/dev/null 2>&1 || erro "O Fire TV ($IP) não respondeu. Abra o app Diego Cast na TV."
ok "Fire TV pronto"

if [ "$MODO" = "parear" ]; then
  if [ -z "$CODIGO" ]; then
    echo "   Na TV: abra o Diego Cast e escolha \"Parear um Mac\"."
    read -r -p "   Código mostrado na TV: " CODIGO
  fi
  CODIGO=$(printf '%s' "$CODIGO" | tr '[:lower:]' '[:upper:]' | tr -cd 'A-Z0-9')
  [ ${#CODIGO} -eq 20 ] || erro "O código tem 20 letras e números (os traços são opcionais)."
  printf '%s\n' "$CODIGO" | "$BIN" --host "$IP" --control-port "$CPORT" --check --key-stdin
  case $? in
    0) ;;
    5) erro "O código não confere com o mostrado na TV (confira as letras; o código muda se você segurar OK no botão)." ;;
    6) erro "A TV em $IP não respondeu ao pareamento: o app da TV está desatualizado. Rode ./instalar-cast.sh" ;;
    *) erro "Não consegui falar com a TV em $IP." ;;
  esac
  CONTA=tv; [ -n "$NOME" ] && CONTA="aparelho:$NOME"
  kc_put DiegoCast "$CONTA" "$CODIGO" "Diego Cast (pareamento com ${NOME:-a TV})"
  [ "$(kc_get DiegoCast "$CONTA")" = "$CODIGO" ] || erro "Não consegui guardar o código no Chaveiro."
  ok "Mac pareado com ${NOME:-a TV}. O código ficou guardado no Chaveiro; não precisa digitar de novo."
  exit 0
fi

if [ "$MODO" = "abrir" ]; then
  [ -n "$ABRIR" ] || erro "Diga qual aula: ./projetar.sh --abrir aulas/aula01.html"
  [ -n "$CHAVE" ] || erro "Este Mac ainda não foi pareado. Rode: ./projetar.sh --parear"
  printf '%s\n' "$CHAVE" | "$BIN" --host "$IP" --control-port "$CPORT" --open "$ABRIR" --title "$TITULO" --key-stdin
  case $? in
    0) exit 0 ;;
    5) erro "A TV não reconheceu este Mac. Pareie de novo: ./projetar.sh --parear" ;;
    6) erro "O app da TV não sabe abrir aulas ainda: atualize com ./instalar-cast.sh" ;;
    8) erro "A TV só abre aulas de diegocordeiro.github.io/slides" ;;
    *) erro "Não consegui falar com a TV em $IP." ;;
  esac
fi

# ---------------------------------------------------------------- controle remoto → slides (cifrado)
# O canal de controle fica sempre ligado: além das teclas, a TV pede por ele os quadros-chave
CTRL_ARGS=(--control-port "$CPORT")
if [ "$CONTROLE" = "1" ]; then
  if [ "$TIPO" = "toque" ]; then
    ok "Toque ligado (cifrado): tocar na tela de $NOME controla o mouse do Mac"
  else
    ok "Controle do Fire TV ligado (cifrado): ◀ ▶ e OK passam os slides"
  fi
else
  CTRL_ARGS+=(--no-keys)
fi

caffeinate -dimsu -w $$ >/dev/null 2>&1 &
CAF_PID=$!

# ---------------------------------------------------------------- transmissão
echo
ok "Projetando a tela $TELA em $IP  (qualidade: $QUAL · ${W}x${H} · até ${FPS} fps · $(echo $CODEC | tr a-z A-Z) · cifrado)"
echo "   Ctrl+C para parar."
echo
FALHA_DESDE=0
while [ "$PAROU" = "0" ]; do
  INICIO=$(date +%s)
  capturar --host "$IP" --port "$VPORT" "${CTRL_ARGS[@]}" "${EXTRA_CAP[@]}"
  RC=$?
  [ $(( $(date +%s) - INICIO )) -ge 30 ] && FALHA_DESDE=0     # a sessão chegou a funcionar: zera a contagem
  [ "$PAROU" = "1" ] && break
  case "$RC" in
    3) permissao; limpar; exit 1 ;;
    4) erro "Não foi possível usar a tela $TELA" ;;
    7) aviso "A TV não decodifica HEVC: passando para H.264"; CODEC=h264; continue ;;
    10) erro "A TV não voltou em 2 minutos. Abra o Diego Cast na TV e projete de novo." ;;
    9)  # a tela do aparelho mudou (Fold aberto/fechado ou girou): refaz a tela virtual no novo tamanho
      sleep 1.2
      R=$(descobrir 2.5 | awk -F'|' -v ip="$IP" '$1 == ip {print; exit}')
      [ -n "$R" ] && usar_linha "$R"
      case "$QUAL" in alta) BR=14000000 ;; leve) BR=4000000 ;; slides) BR=6000000 ;; *) BR=9000000 ;; esac
      ajustar_tamanho
      EXTRA_CAP=(--hidpi --device-size "$TAMANHO" --screen-name "Diego Cast ($NOME)")
      echo; ok "A tela de $NOME mudou: ${W}x${H}"
      continue ;;
    6) erro "O app da TV está desatualizado para esta versão do Mac. Rode ./instalar-cast.sh" ;;
    5) erro "A TV não reconheceu este Mac (o código foi trocado na TV?). Pareie de novo: ./projetar.sh --parear" ;;
  esac
  # Sem conexão com a TV: insiste por até 2 minutos no total, depois desiste com aviso
  [ "$FALHA_DESDE" = "0" ] && FALHA_DESDE=$(date +%s)
  if [ $(( $(date +%s) - FALHA_DESDE )) -ge 120 ]; then
    erro "A TV não respondeu por 2 minutos. Abra o Diego Cast na TV e projete de novo."
  fi
  echo
  aviso "RECONECTANDO: sem resposta da TV ($IP). Tentando de novo em 5s..."
  sleep 5
done
