#!/usr/bin/env python3
"""Casa as palavras de duas tomadas da mesma fala e devolve o mapa de tempo de uma para a outra.

Serve para regravar a narração sem refazer a animação: cada instante marcado na tomada antiga (a entrada de um
elemento, um corte de tela) é levado para o instante em que a mesma palavra é dita na tomada nova.

Uso:
  python3 casar_tomadas.py ANTIGA.transcript.json NOVA.transcript.json [--out MAPA.json]
      [--manter-antiga ARQ.json] [--manter-nova ARQ.json] [--cortar-pausas 0.9] [--respiro 0.3]
      [--passo 0.7] [--sem-fim]

  --manter-*       trechos `keep` (o `.takes.json` do /tomada, ou uma lista [[ini, fim], ...]) que a montagem usa de
                   cada tomada; os tempos do mapa passam a ser os do vídeo já montado com esses trechos
  --cortar-pausas  sem --manter-nova: calcula os trechos da tomada nova tirando pausas maiores que S segundos
                   (0 = não corta), deixando --respiro de cada lado; o resultado vai em "manter" na saída
  --passo          distância mínima, em segundos da tomada antiga, entre duas âncoras do mapa
  --sem-fim        não amarra o fim de uma tomada ao fim da outra (quando a nova tem texto a mais no final)

Saída (JSON): "mapa" [[t_antigo, t_novo], ...] crescente, começando em [0, 0]; "dur_antiga" e "dur_nova"; "manter";
"casadas" e "palavras_antiga"/"palavras_nova"; "sem_par" (palavras da antiga que a nova não tem) e "novas" (o contrário,
com o instante): é onde a animação antiga não tem o que mostrar e precisa de cena nova.
Use o mapa com `numpy.interp(t, antigos, novos)`, ou com a classe `Remapeada` de `skills/videoaula/templates/base_cenas.py`.
A comparação ignora maiúsculas, acentos e pontuação. Só biblioteca padrão.
"""
import argparse
import difflib
import json
import re
import sys
import unicodedata


def norm(w: str) -> str:
    return re.sub(r"[^a-z0-9]", "", unicodedata.normalize("NFD", w.lower()).encode("ascii", "ignore").decode())


def palavras(caminho) -> list:
    """[(texto, início, fim)] de um `.transcript.json` do transcribe.py (ou de uma lista de segmentos)."""
    j = json.load(open(caminho, encoding="utf-8"))
    segs = j["segments"] if isinstance(j, dict) else j
    out = []
    for s in segs:
        for w in s.get("words") or []:
            t = w.get("word", w.get("w", ""))
            if norm(t):
                out.append((t.strip(), float(w.get("start", w.get("s"))), float(w.get("end", w.get("e")))))
    if not out:
        sys.exit(f"{caminho}: sem tempos por palavra (transcreva com o transcribe.py)")
    return out


def ler_manter(caminho):
    j = json.load(open(caminho, encoding="utf-8"))
    j = j.get("keep", j.get("manter")) if isinstance(j, dict) else j
    return [(float(a), float(b)) for a, b in j]


def sem_pausas(ws, pausa, respiro, cauda=0.75) -> list:
    """Trechos a manter tirando as pausas maiores que `pausa`."""
    man, a = [], max(0.0, ws[0][1] - respiro)
    for i in range(1, len(ws)):
        if pausa and ws[i][1] - ws[i - 1][2] > pausa:
            man.append((round(a, 2), round(ws[i - 1][2] + respiro, 2)))
            a = ws[i][1] - respiro
    man.append((round(a, 2), round(ws[-1][2] + cauda, 2)))
    return man


def no_montado(manter, t) -> float:
    """Instante `t` da tomada no vídeo montado só com os trechos `manter`."""
    ac = 0.0
    for a, b in manter:
        if t < b:
            return ac + max(t, a) - a
        ac += b - a
    return ac


def casar(antiga, nova, man_a=None, man_n=None, passo=0.7, fim=True) -> dict:
    def tempo(man, t):
        return no_montado(man, t) if man else t

    va = [(norm(w), tempo(man_a, s), w) for w, s, e in antiga if not man_a or any(a <= s < b for a, b in man_a)]
    vn = [(norm(w), tempo(man_n, s), w) for w, s, e in nova if not man_n or any(a <= s < b for a, b in man_n)]
    sm = difflib.SequenceMatcher(None, [x[0] for x in va], [x[0] for x in vn], autojunk=False)
    blocos = sm.get_matching_blocks()
    pares = [(va[i + k][1], vn[j + k][1]) for i, j, m in blocos for k in range(m)]
    mapa, ult = [(0.0, 0.0)], (-9.0, -9.0)
    for o, n in pares:
        if o > ult[0] + passo and n > ult[1] + min(passo, 0.3) and o > 0.3 and n > 0.3:
            mapa.append((round(o, 2), round(n, 2)))
            ult = (o, n)
    dur_a = sum(b - a for a, b in man_a) if man_a else antiga[-1][2]
    dur_n = sum(b - a for a, b in man_n) if man_n else nova[-1][2]
    if fim and dur_a > mapa[-1][0] and dur_n > mapa[-1][1]:
        mapa.append((round(dur_a, 2), round(dur_n, 2)))
    casa_a = {i + k for i, j, m in blocos for k in range(m)}
    casa_n = {j + k for i, j, m in blocos for k in range(m)}
    return {"mapa": [list(p) for p in mapa], "dur_antiga": round(dur_a, 2), "dur_nova": round(dur_n, 2),
            "casadas": len(pares), "palavras_antiga": len(va), "palavras_nova": len(vn),
            "sem_par": [va[i][2] for i in range(len(va)) if i not in casa_a],
            "novas": [[vn[i][2], round(vn[i][1], 2)] for i in range(len(vn)) if i not in casa_n]}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("antiga")
    ap.add_argument("nova")
    ap.add_argument("--out")
    ap.add_argument("--manter-antiga")
    ap.add_argument("--manter-nova")
    ap.add_argument("--cortar-pausas", type=float, default=0.0)
    ap.add_argument("--respiro", type=float, default=0.3)
    ap.add_argument("--passo", type=float, default=0.7)
    ap.add_argument("--sem-fim", action="store_true")
    a = ap.parse_args()
    wa, wn = palavras(a.antiga), palavras(a.nova)
    man_a = ler_manter(a.manter_antiga) if a.manter_antiga else None
    man_n = ler_manter(a.manter_nova) if a.manter_nova else (sem_pausas(wn, a.cortar_pausas, a.respiro) if a.cortar_pausas else None)
    r = casar(wa, wn, man_a, man_n, a.passo, not a.sem_fim)
    r["manter"] = [list(p) for p in man_n] if man_n else None
    txt = json.dumps(r, ensure_ascii=False, indent=1)
    if a.out:
        open(a.out, "w", encoding="utf-8").write(txt + "\n")
    else:
        print(txt)
    pct = 100 * r["casadas"] / max(1, r["palavras_antiga"])
    print(f"{r['casadas']} de {r['palavras_antiga']} palavras da tomada antiga casadas ({pct:.0f}%), {len(r['mapa'])} âncoras; "
          f"{r['dur_antiga']} s -> {r['dur_nova']} s; {len(r['novas'])} palavras novas" + (f" -> {a.out}" if a.out else ""), file=sys.stderr)
    if pct < 60:
        print("AVISO: menos de 60% das palavras casaram; o texto mudou demais para reaproveitar a cena inteira", file=sys.stderr)
        sys.exit(3)


if __name__ == "__main__":
    main()
