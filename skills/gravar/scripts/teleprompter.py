#!/usr/bin/env python3
"""Teleprompter com câmera ao lado, guia de enquadramento e gravação integrada. Interface em Qt (PySide6).

Uso: uv run --with PySide6 python teleprompter.py ROTEIRO.md [--parte N|TÍTULO] [--ensaio] [--dir PASTA] [--nome NOME]
       [--pps 2.2] [--max 180] [--tela NOME] [--janela] [--sem-camera] [--camera /dev/video0] [--tamanho 1280x720]
       [--ganho 0] [--recorte ZOOM[:CX:CY]] [--cor #22d3ee]

  ROTEIRO.md    falas no formato do `roteiro.py` (partes em `## `, itens numerados, **obrigatória**, (dica), [pausa N: gesto])
  --parte       número (1 = primeira) ou trecho do título; sem ela, a primeira parte
  --ensaio      só rola o texto, não grava
  --dir         onde gravar (padrão `originais/` se existir, senão a pasta atual); --nome é o prefixo do arquivo
  --pps         palavras por segundo no início (↑ e ↓ ajustam durante a leitura)
  --max         duração máxima da tomada, em segundos
  --tela        monitor onde abrir (começo do nome, ex.: eDP = tela do notebook, onde costuma ficar a webcam)
  --recorte     mostra, tracejado, o que sobra do quadro se a montagem aproximar a câmera: ZOOM (1.3 = 130%) e o
                centro do recorte em fração do quadro (padrão 0.5:0.5)
  --cor         cor de destaque (a da marca do projeto, por exemplo)

Teclas:  Enter  começa (grava, salvo --ensaio); de novo, encerra     Espaço  pausa e retoma a rolagem
         ↑ / ↓  mais rápido / mais devagar          ← / →   volta / avança uma fala
         + / -  letra maior / menor                 F       tela cheia liga/desliga
         R      recomeça a tomada do zero (a que estava em curso vai para PASTA/descartadas/)
         Esc    termina (encerra a gravação) e fecha

Guia de enquadramento sobre a prévia (espelhada): cabeça na oval, olhos na linha pontilhada, ombros na linha cheia.
A linha de leitura fica no alto, perto da câmera, para o olhar não descer. Gravação e prévia só no Linux (V4L2 +
PipeWire/PulseAudio, pelo `gravar_tomada.sh`); com `--ensaio --sem-camera` o teleprompter roda em qualquer sistema.
"""
import argparse, atexit, os, pathlib, re, signal, subprocess, sys, tempfile, threading, time

AQUI = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(AQUI))
import roteiro  # noqa: E402

ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
ap.add_argument("roteiro"); ap.add_argument("--parte"); ap.add_argument("--ensaio", action="store_true")
ap.add_argument("--dir"); ap.add_argument("--nome"); ap.add_argument("--pps", type=float, default=2.2)
ap.add_argument("--max", type=int, default=180); ap.add_argument("--tela"); ap.add_argument("--janela", action="store_true")
ap.add_argument("--sem-camera", action="store_true"); ap.add_argument("--camera", default="/dev/video0")
ap.add_argument("--tamanho", default="1280x720"); ap.add_argument("--ganho", default="0")
ap.add_argument("--recorte"); ap.add_argument("--cor", default="#22d3ee")
ap.add_argument("--teste", type=float, default=0, help=argparse.SUPPRESS)      # fecha sozinho depois de N s (testes)
ap.add_argument("--foto", help=argparse.SUPPRESS); ap.add_argument("--auto", action="store_true", help=argparse.SUPPRESS)
A = ap.parse_args()

PARTE = roteiro.carregar(A.roteiro, A.parte)
TITULO = PARTE["titulo"] or pathlib.Path(A.roteiro).stem
# cada fala vira [(texto, estilo, segundos)]; a pausa combinada entra como último item, estilo "p"
FALAS_P = [[(w, e, 0) for w, e in f["palavras"]] + ([(f"⏸  {f['pausa'][0]:g} s · {f['pausa'][1]}", "p", f["pausa"][0])] if f["pausa"] else [])
           for f in PARTE["falas"]]
N_PAL, PAUSAS_S = PARTE["n_palavras"], PARTE["pausas_s"]
LINUX = sys.platform.startswith("linux")
ENSAIO = A.ensaio
CAM = not A.sem_camera and LINUX and os.path.exists(A.camera)
DIR = pathlib.Path(A.dir or ("originais" if os.path.isdir("originais") else "."))
NOME = A.nome or (re.sub(r"[^a-z0-9]+", "-", TITULO.lower().encode("ascii", "ignore").decode()).strip("-")[:40] or f"parte{PARTE['indice']}")
PREV = os.path.join("/dev/shm" if os.path.isdir("/dev/shm") else tempfile.gettempdir(), f"ve-teleprompter-{os.getpid()}.ppm")
GRAVADOR = str(AQUI / "gravar_tomada.sh")
REC = None                                                   # (zoom, cx, cy) do recorte mostrado na prévia
if A.recorte:
    r = [float(x) for x in A.recorte.split(":")]
    REC = (max(1.0, r[0]), r[1] if len(r) > 1 else 0.5, r[2] if len(r) > 2 else 0.5)

if LINUX and os.environ.get("WAYLAND_DISPLAY"): os.environ.setdefault("QT_QPA_PLATFORM", "wayland;xcb")
from PySide6.QtCore import Qt, QTimer, QRectF, QPointF  # noqa: E402
from PySide6.QtGui import (QColor, QFont, QFontDatabase, QFontMetricsF, QGuiApplication, QImage, QLinearGradient,  # noqa: E402
                           QPainter, QPainterPath, QPen)
from PySide6.QtWidgets import QApplication, QWidget  # noqa: E402

FUNDO, FUNDO2, BRANCO = QColor("#06090d"), QColor("#0b1620"), QColor("#FFFFFF")
DESTAQUE = QColor(A.cor) if QColor(A.cor).isValid() else QColor("#22d3ee")
FUTURA, LIDA, CINZA, VERM, CARTAO = QColor("#93a4af"), QColor("#33434e"), QColor("#7d8d98"), QColor("#ff4d4f"), QColor("#111c26")
AMARELO, ESCURO = QColor("#ffd166"), QColor("#04202c")
AE = Qt.AlignmentFlag


def tom(alfa):
    c = QColor(DESTAQUE); c.setAlpha(alfa); return c


class Tele(QWidget):
    def __init__(self):
        super().__init__()
        self.setWindowTitle(f"Teleprompter · {TITULO}")
        fams = QFontDatabase.families()
        self.fam = next((f for f in ("Inter", "Noto Sans", "Segoe UI", "Helvetica Neue", "Ubuntu", "DejaVu Sans") if f in fams), self.font().family())
        self.tam, self.pps = 46, A.pps
        self.pos, self.rodando, self.fim, self.t0 = 0.0, False, False, None
        self.grav, self.arquivo, self.aviso, self.conta = None, "", "", ""
        self.previa, self.img, self.mt, self.linhas, self.ini_fala, self.geo, self.pausas = None, None, 0, [], [], None, []
        self.pausas_feitas, self.espera_ate, self.conta_pausa, self.ultimo_r = set(), 0.0, 0, 0.0
        self.ultimo = time.time(); self.decorrido = 0.0
        self.timer = QTimer(self); self.timer.timeout.connect(self.tique); self.timer.start(16)
        self.tcam = QTimer(self); self.tcam.timeout.connect(self.ler_camera); self.tcam.start(100)
        if CAM: self.previa_ligar()
        if A.teste:
            QTimer.singleShot(700, self.comecar if A.auto else self.soltar); QTimer.singleShot(int(A.teste * 1000), self.fim_teste)

    # ---------- texto
    def fonte(self, peso=QFont.Weight.Medium, tam=None, esp=0.0):
        f = QFont(self.fam); f.setPixelSize(max(8, int(tam or self.px()))); f.setWeight(peso)
        f.setLetterSpacing(QFont.SpacingType.AbsoluteSpacing, esp); f.setHintingPreference(QFont.HintingPreference.PreferNoHinting); return f

    def px(self): return self.tam * self.height() / 1080 * 1.45

    def area(self):
        W, H = self.width(), self.height()
        cw = W * 0.25 if CAM else 0
        x0 = W * 0.07; larg = W - x0 - (cw + W * 0.07 if CAM else W * 0.07)
        return x0, larg, QRectF(W - cw - W * 0.025, H * 0.10, cw, cw * 9 / 16)

    def montar(self):
        x0, larg, _ = self.area()
        fn, fb = QFontMetricsF(self.fonte()), QFontMetricsF(self.fonte(QFont.Weight.Bold))
        alt, esp = fn.height() * 1.22, fn.horizontalAdvance(" ")
        self.linhas, self.ini_fala, self.pausas, y = [], [], [], 0.0
        for i, fala in enumerate(FALAS_P):
            self.ini_fala.append(len(self.linhas)); x, linha = 0.0, []
            for w, e, seg in fala:
                if e == "p":                                    # pausa combinada: linha própria, e a rolagem espera nela
                    if linha: self.linhas.append((y, i, linha)); y += alt
                    self.pausas.append((y, seg)); self.linhas.append((y, i, [(0.0, w, e)])); y += alt; x, linha = 0.0, []
                    continue
                lw = fb.horizontalAdvance(w)                    # mede em negrito: a linha não muda ao ser destacada
                if linha and not re.search(r"\w", w): x -= esp   # pontuação solta cola na palavra anterior
                elif linha and x + lw > larg: self.linhas.append((y, i, linha)); y += alt; x, linha = 0.0, []
                linha.append((x, w, e)); x += lw + esp
            if linha: self.linhas.append((y, i, linha)); y += alt
            y += alt * 0.6                                      # respiro entre falas
        self.alt = alt; self.span = max(1.0, self.linhas[-1][0])
        self.geo = (self.width(), self.height(), self.tam)

    def linha_atual(self):
        y = self.pos * self.span
        return min(range(len(self.linhas)), key=lambda k: abs(self.linhas[k][0] - y))

    def ir_fala(self, d):
        i = max(0, min(len(FALAS_P) - 1, self.linhas[self.linha_atual()][1] + d))
        self.pos = self.linhas[self.ini_fala[i]][0] / self.span; self.fim = False

    # ---------- desenho
    def pilula(self, p, x, y, txt, cor_txt, fundo, ponto=None, h=None):
        H = self.height(); h = h or H * 0.042; f = self.fonte(QFont.Weight.DemiBold, h * 0.44, 0.6); p.setFont(f)
        tw = QFontMetricsF(f).horizontalAdvance(txt); pad = h * 0.5; extra = h * 0.5 if ponto else 0
        r = QRectF(x, y, tw + pad * 2 + extra, h)
        p.setPen(Qt.PenStyle.NoPen); p.setBrush(fundo); p.drawRoundedRect(r, h / 2, h / 2)
        if ponto: p.setBrush(ponto); p.drawEllipse(QPointF(x + pad + h * 0.12, y + h / 2), h * 0.15, h * 0.15)
        p.setPen(cor_txt); p.drawText(QRectF(x + pad + extra, y, tw + 2, h), AE.AlignVCenter | AE.AlignLeft, txt)
        return r.right()

    def guia(self, p, rc):
        """Enquadramento sobre a prévia: eixo, oval da cabeça (centro a 38% da altura), linha dos olhos e dos ombros."""
        p.setBrush(Qt.BrushStyle.NoBrush); cx, cy = rc.center().x(), rc.top() + rc.height() * 0.38
        p.setPen(QPen(tom(90), 1)); p.drawLine(QPointF(cx, rc.top()), QPointF(cx, rc.bottom()))
        p.setPen(QPen(tom(230), 2.2)); p.drawEllipse(QPointF(cx, cy), rc.width() * 0.095, rc.height() * 0.215)
        p.drawLine(QPointF(rc.left() + rc.width() * 0.24, rc.top() + rc.height() * 0.63), QPointF(rc.left() + rc.width() * 0.76, rc.top() + rc.height() * 0.63))
        if REC:                                                 # o que sobra depois da aproximação da montagem
            z, rx, ry = REC; lw, lh = rc.width() / z, rc.height() / z
            x0 = min(max((1 - rx) * rc.width() - lw / 2, 0), rc.width() - lw)       # 1 - rx: a prévia é espelhada
            y0 = min(max(ry * rc.height() - lh / 2, 0), rc.height() - lh)
            p.setPen(QPen(QColor(255, 209, 102, 220), 1.6, Qt.PenStyle.DashLine)); p.drawRect(QRectF(rc.left() + x0, rc.top() + y0, lw, lh))
        p.setPen(QPen(tom(150), 1, Qt.PenStyle.DotLine)); ye = rc.top() + rc.height() * 0.335
        p.drawLine(QPointF(rc.left() + rc.width() * 0.36, ye), QPointF(rc.left() + rc.width() * 0.64, ye))

    def paintEvent(self, _):
        if self.geo != (self.width(), self.height(), self.tam): self.montar()
        p = QPainter(self); p.setRenderHints(QPainter.RenderHint.Antialiasing | QPainter.RenderHint.TextAntialiasing | QPainter.RenderHint.SmoothPixmapTransform)
        W, H = self.width(), self.height()
        g = QLinearGradient(0, 0, 0, H); g.setColorAt(0, FUNDO2); g.setColorAt(1, FUNDO); p.fillRect(self.rect(), g)
        x0, larg, rc = self.area(); yl = H * 0.27                    # linha de leitura, no alto, perto da webcam
        la = self.linha_atual(); fa = self.linhas[la][1]; base = yl - self.pos * self.span
        fx = QRectF(x0 - W * 0.022, yl - self.alt * 0.56, larg + W * 0.034, self.alt * 1.10)
        gl = QLinearGradient(fx.left(), 0, fx.right(), 0); gl.setColorAt(0, tom(46)); gl.setColorAt(1, tom(8))
        p.setPen(Qt.PenStyle.NoPen); p.setBrush(gl); p.drawRoundedRect(fx, 14, 14)
        p.setBrush(DESTAQUE); p.drawRoundedRect(QRectF(fx.left(), fx.top(), W * 0.0035, fx.height()), 3, 3)
        fn, fb = self.fonte(), self.fonte(QFont.Weight.Bold); m = QFontMetricsF(fn); desl = (m.ascent() - m.descent()) / 2
        topo, pe = H * 0.085, H * 0.90
        for k, (y, i, linha) in enumerate(self.linhas):
            yc = base + y
            if yc < topo - self.alt or yc > pe + self.alt: continue
            for x, w, e in linha:
                if e == "p": cor = AMARELO
                elif i < fa or (i == fa and k < la): cor = LIDA
                elif e == "d": cor = CINZA
                elif k == la: cor = DESTAQUE if e == "b" else BRANCO
                elif e == "b": cor = tom(200)
                elif i == fa: cor = QColor("#e6eef2")
                else: cor = FUTURA
                p.setFont(self.fonte(QFont.Weight.DemiBold, self.px() * 0.62) if e == "p" else (fb if (e == "b" or k == la) else fn)); p.setPen(cor)
                p.drawText(QPointF(x0 + x, yc + desl), w)
        for y0, y1, a0, a1 in ((topo, topo + self.alt * 0.9, 255, 0), (pe - self.alt * 2.2, pe + self.alt, 0, 255)):     # esmaece em cima e embaixo
            gm = QLinearGradient(0, y0, 0, y1); c0, c1 = QColor(FUNDO2 if y0 < H / 2 else FUNDO), QColor(FUNDO2 if y0 < H / 2 else FUNDO)
            c0.setAlpha(a0); c1.setAlpha(a1); gm.setColorAt(0, c0); gm.setColorAt(1, c1)
            p.fillRect(QRectF(0, y0, x0 + larg + W * 0.02, y1 - y0), gm)
        p.fillRect(QRectF(0, pe + self.alt, x0 + larg + W * 0.02, H), FUNDO)
        p.fillRect(QRectF(0, 0, x0 + larg + W * 0.02, topo), FUNDO2)
        # progresso e pílulas de estado
        p.fillRect(QRectF(0, 0, W, H * 0.005), QColor("#16242f")); p.fillRect(QRectF(0, 0, W * self.pos, H * 0.005), DESTAQUE)
        dur = N_PAL / self.pps + PAUSAS_S; seg = self.decorrido; py = H * 0.026; claro = QColor("#cfdbe2")
        x = self.pilula(p, x0 - W * 0.022, py, f"PARTE {PARTE['indice']}  ·  {TITULO.upper()}"[:70], claro, CARTAO)
        if self.grav and self.arquivo: x = self.pilula(p, x + W * 0.008, py, f"REC  {int(seg // 60):02d}:{int(seg % 60):02d}", BRANCO, VERM, BRANCO)
        elif ENSAIO: x = self.pilula(p, x + W * 0.008, py, f"ENSAIO  {int(seg // 60):02d}:{int(seg % 60):02d}", ESCURO, DESTAQUE)
        else: x = self.pilula(p, x + W * 0.008, py, "PRONTO PARA GRAVAR", claro, CARTAO, VERM)
        x = self.pilula(p, x + W * 0.008, py, f"~{dur:.0f} s  ·  {self.pps:.1f} palavras/s", CINZA, CARTAO)
        if self.t0 and not self.rodando and not self.fim: x = self.pilula(p, x + W * 0.008, py, "PAUSADO", ESCURO, AMARELO)
        if self.grav and self.arquivo and not self.fim: x = self.pilula(p, x + W * 0.008, py, "Enter encerra  ·  R recomeça", claro, CARTAO)
        if self.conta_pausa: x = self.pilula(p, x + W * 0.008, py, f"PAUSA  {self.conta_pausa}", ESCURO, AMARELO)
        if self.aviso: self.pilula(p, x + W * 0.008, py, self.aviso[:80], claro, CARTAO)
        if CAM:                                                 # câmera, em cartão arredondado, com a guia
            caminho = QPainterPath(); caminho.addRoundedRect(rc, 18, 18)
            p.save(); p.setClipPath(caminho); p.fillRect(rc, QColor("#000000"))
            if self.img: p.drawImage(rc, self.img)
            self.guia(p, rc)
            p.restore(); p.setPen(QPen(QColor("#22343f"), 2)); p.setBrush(Qt.BrushStyle.NoBrush); p.drawPath(caminho)
            p.setFont(self.fonte(QFont.Weight.Medium, H * 0.017, 0.4)); p.setPen(CINZA)
            p.drawText(QRectF(rc.left(), rc.bottom() + H * 0.008, rc.width(), H * 0.03), AE.AlignCenter, "Cabeça na oval  ·  ombros na linha")
        if not self.t0 and not self.grav:                       # dicas de teclado (somem ao começar)
            xk, yk = (rc.left() if CAM else x0), (rc.bottom() + H * 0.06 if CAM else H * 0.93)
            dicas = (("Enter", "começar" if ENSAIO else "gravar; de novo, encerra"), ("Espaço", "pausar o texto"), ("R", "recomeçar a tomada"),
                     ("↑ ↓", "velocidade"), ("← →", "trocar de fala"), ("+ −", "tamanho da letra"), ("Esc", "terminar"))
            for tecla, oque in (dicas if CAM else dicas[:1]):
                fim = self.pilula(p, xk, yk, tecla, QColor("#dfe8ed"), QColor("#1b2a35"), h=H * 0.034)
                p.setFont(self.fonte(QFont.Weight.Medium, H * 0.018)); p.setPen(CINZA)
                p.drawText(QRectF(fim + W * 0.006, yk, W * 0.2, H * 0.034), AE.AlignVCenter | AE.AlignLeft, oque); yk += H * 0.045
        if self.conta:                                          # contagem regressiva por cima de tudo
            p.fillRect(self.rect(), QColor(6, 9, 13, 170)); p.setFont(self.fonte(QFont.Weight.Bold, H * 0.30)); p.setPen(BRANCO)
            p.drawText(QRectF(0, 0, x0 * 2 + larg, H), AE.AlignCenter, self.conta)
        p.end()

    # ---------- tempo, câmera e gravação
    def tique(self):
        agora = time.time(); dt = agora - self.ultimo; self.ultimo = agora
        if self.rodando and self.linhas:
            self.decorrido += dt
            if agora < self.espera_ate:
                self.conta_pausa = int(self.espera_ate - agora) + 1; self.update(); return
            self.conta_pausa = 0
            for yp, seg in self.pausas:
                if yp not in self.pausas_feitas and self.pos * self.span >= yp - 1:
                    self.pausas_feitas.add(yp); self.pos = yp / self.span; self.espera_ate = agora + seg; self.update(); return
            self.pos = min(1.0, self.pos + dt / (max(N_PAL, 4) / self.pps))
            if self.pos >= 1.0 and not self.fim:
                self.fim = True; self.rodando = False; QTimer.singleShot(1800, self.encerrar)   # respiro no fim
        self.update()

    def previa_ligar(self):
        if self.previa or not CAM: return
        self.previa = subprocess.Popen(["ffmpeg", "-hide_banner", "-loglevel", "quiet", "-y", "-f", "v4l2", "-input_format", "mjpeg",
            "-video_size", A.tamanho, "-framerate", "30", "-i", A.camera, "-vf", "fps=10,scale=640:-2,hflip",
            "-c:v", "ppm", "-f", "image2", "-update", "1", "-atomic_writing", "1", PREV], stdin=subprocess.DEVNULL)

    def previa_desligar(self):
        pr, self.previa = self.previa, None
        if pr:
            pr.terminate()
            try: pr.wait(timeout=3)
            except Exception: pr.kill()

    def ler_camera(self):
        try:
            mt = os.stat(PREV).st_mtime_ns
            if mt != self.mt:
                im = QImage(PREV)
                if not im.isNull(): self.img, self.mt = im, mt
        except OSError: pass

    def soltar(self): self.t0 = time.time(); self.rodando = True

    def ler_gravador(self, pr):
        for ln in pr.stdout:
            ln = ln.strip()
            if ln.startswith("gravando em"): self.conta = ln.split()[-1].strip(".")
            elif ln.startswith("aquecendo"): self.conta = "…"           # a câmera acorda antes da contagem
            elif ln.startswith("GRAVANDO"):
                self.conta = ""; self.arquivo = ln.split("->")[1].rsplit("(", 1)[0].strip()
                time.sleep(1.0)                                # 1 s de silêncio antes de o texto andar
                if self.grav is pr: self.soltar()
            elif ln.startswith(("pronto", "FALHOU")):
                if self.grav is pr: self.aviso = ln; self.grav = None; self.conta = ""

    def comecar(self):
        if self.grav and self.t0 and not self.fim:             # Enter de novo: terminei de falar, encerra já
            self.fim = True; self.rodando = False; QTimer.singleShot(1200, self.encerrar); return
        if self.t0 or self.grav: return
        if ENSAIO: self.soltar(); return
        self.previa_desligar()                                 # solta a câmera para o gravador
        cmd = ["bash", GRAVADOR, NOME, str(A.max), "--dir", str(DIR), "--camera", A.camera, "--tamanho", A.tamanho, "--ganho", str(A.ganho)]
        if CAM: cmd += ["--previa", PREV]
        self.aviso = ""
        self.grav = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, start_new_session=True)
        threading.Thread(target=self.ler_gravador, args=(self.grav,), daemon=True).start()

    def pedir_parada(self): subprocess.run(["bash", GRAVADOR, "--parar", "--dir", str(DIR)], capture_output=True)

    def parar_gravador(self, pr, espera=5):
        """Encerra o gravador e garante que nada fica segurando a câmera (nem durante a contagem)."""
        if pr is None: return
        self.pedir_parada()
        try: pr.wait(timeout=espera)
        except Exception:
            for sinal in (signal.SIGINT, signal.SIGTERM, signal.SIGKILL):
                try: os.killpg(pr.pid, sinal)
                except ProcessLookupError: break
                try: pr.wait(timeout=2); break
                except Exception: pass
        try: (DIR / ".gravando.pid").unlink()
        except OSError: pass

    def recomecar(self):
        """R: a tomada em curso vai para PASTA/descartadas/ e começa outra do zero."""
        pr, arq = self.grav, self.arquivo
        if time.time() - self.ultimo_r < 1.5: return           # R repetido sem querer
        self.ultimo_r = time.time()
        if pr: self.grav = None; self.parar_gravador(pr, espera=(5 if arq else 0.3))
        if arq and (pr or self.fim) and pathlib.Path(arq).exists():
            lixo = DIR / "descartadas"; lixo.mkdir(parents=True, exist_ok=True)
            for f in (pathlib.Path(arq), pathlib.Path(arq).with_suffix(".inicio")):
                if f.exists(): f.rename(lixo / f"{int(time.time())}-{f.name}")
        self.pos, self.rodando, self.fim, self.t0, self.decorrido = 0.0, False, False, None, 0.0
        self.pausas_feitas, self.espera_ate, self.conta_pausa = set(), 0.0, 0
        self.arquivo, self.conta, self.aviso = "", "", ("tomada descartada" if arq else "")
        if ENSAIO: self.previa_ligar()
        elif pr or arq: self.comecar()

    def encerrar(self):
        if self.grav: self.pedir_parada()

    def fim_teste(self):
        if A.foto: self.grab().save(A.foto)
        print("falas:", len(FALAS_P), "palavras:", N_PAL, "linhas:", len(self.linhas), "pausas:", len(self.pausas), "janela:", self.width(), self.height())
        self.close()

    def closeEvent(self, ev):
        self.parar_gravador(self.grav); self.grav = None
        self.previa_desligar()
        try: os.remove(PREV)
        except OSError: pass
        if self.arquivo and pathlib.Path(self.arquivo).exists(): print("gravado:", self.arquivo)
        ev.accept()

    def keyPressEvent(self, ev):
        k = ev.key(); K = Qt.Key
        if k in (K.Key_Return, K.Key_Enter): self.comecar()
        elif k == K.Key_Space and self.t0 and not self.fim: self.rodando = not self.rodando
        elif k == K.Key_Up: self.pps = min(4.0, round(self.pps + 0.1, 1))
        elif k == K.Key_Down: self.pps = max(1.0, round(self.pps - 0.1, 1))
        elif k == K.Key_Left: self.ir_fala(-1)
        elif k == K.Key_Right: self.ir_fala(+1)
        elif k in (K.Key_Plus, K.Key_Equal): self.tam = min(84, self.tam + 3)
        elif k == K.Key_Minus: self.tam = max(24, self.tam - 3)
        elif k == K.Key_R: self.recomecar()
        elif k == K.Key_F: self.showNormal() if self.isFullScreen() else self.showFullScreen()
        elif k in (K.Key_Escape, K.Key_Q): self.close()


app = QApplication(sys.argv[:1])
w = Tele()


def _limpar(*_):
    try: w.parar_gravador(w.grav, espera=3); w.grav = None; w.previa_desligar()
    except Exception: pass


atexit.register(_limpar)
for _s in (signal.SIGINT, signal.SIGTERM) + ((signal.SIGHUP,) if hasattr(signal, "SIGHUP") else ()):
    signal.signal(_s, lambda *a: (_limpar(), os._exit(0)))
_vivo = QTimer(); _vivo.timeout.connect(lambda: None); _vivo.start(200)      # deixa o Python atender os sinais
telas = QGuiApplication.screens()
tela = next((s for s in telas if A.tela and s.name().startswith(A.tela)), QGuiApplication.primaryScreen())
w.setScreen(tela); g = tela.geometry()
if A.janela or A.teste:
    w.setGeometry(g.x() + g.width() // 10, g.y() + 40, max(960, g.width() * 8 // 10), max(540, g.height() * 6 // 10)); w.show()
else:
    w.setGeometry(g); w.showFullScreen()
if w.windowHandle(): w.windowHandle().setScreen(tela)
sys.exit(app.exec())
