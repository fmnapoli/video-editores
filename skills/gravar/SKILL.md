---
name: gravar
description: Grava a locução em câmera com teleprompter, guia de enquadramento e contagem, uma tomada por parte do roteiro, e ajuda a regravar sem refazer a animação. Use para /gravar, "quero gravar minha fala", "abre o teleprompter", "me ajuda a me enquadrar", "vou regravar a narração", "grava as tomadas do roteiro", "a câmera come o começo da gravação".
---

# /gravar — locução em câmera com teleprompter

Siga `${CLAUDE_PLUGIN_ROOT}/docs/convencoes.md` (pastas, nomes de saída, loudness, privacidade). Dependências: `${CLAUDE_PLUGIN_ROOT}/scripts/doctor.sh`.

Gravação e prévia da câmera só no Linux (V4L2 + PipeWire ou PulseAudio). Em outro sistema o teleprompter serve de ensaio (`--ensaio --sem-camera`) e a pessoa grava com o programa dela.

## Passos
1. **Roteiro de fala** em Markdown, uma parte por `## `, uma fala por item numerado. Marcações: `**obrigatória**` (o termo que não pode mudar), `(dica que não se fala)`, `[pausa 2]` e `[pausa 4: o que fazer]` para gesto sem fala (olhar, clicar). Notas de direção ficam antes de uma linha `**FALAS**`. Confira partes e duração estimada:
   ```bash
   python3 "${CLAUDE_PLUGIN_ROOT}/skills/gravar/scripts/roteiro.py" roteiro/falas.md
   ```
   Fala de locução: frases curtas, uma ideia por frase, nada que a pessoa não diria em voz alta. Parte acima de ~45 s costuma pedir várias tentativas: divida.
2. **Ensaio e enquadramento** (não grava). A prévia aparece espelhada ao lado do texto, com a guia: cabeça na oval, olhos na linha pontilhada, ombros na linha cheia.
   ```bash
   uv run --with PySide6 python "${CLAUDE_PLUGIN_ROOT}/skills/gravar/scripts/teleprompter.py" roteiro/falas.md --parte 1 --ensaio
   ```
   Se a montagem vai aproximar a câmera (quadro pequeno no canto, `/camera`), passe `--recorte ZOOM:CX:CY`: o tracejado mostra o que sobra, e o que ficar fora dele não aparece no vídeo. `--tela eDP` abre no monitor em que está a webcam; `--cor` usa a cor da marca.
3. **Gate: a pessoa confirma que está pronta** (enquadramento, luz, microfone, ritmo do texto com ↑ e ↓). Só então grave. A janela é dela: abra o teleprompter e espere, sem mandar teclas.
4. **Grave uma parte por vez**, na ordem em que você abrir:
   ```bash
   uv run --with PySide6 python "${CLAUDE_PLUGIN_ROOT}/skills/gravar/scripts/teleprompter.py" roteiro/falas.md --parte 1 --dir originais --nome parte1
   ```
   Enter começa: a câmera aquece 5 s, vem a contagem 3-2-1, e o texto só anda 1 s depois. Enter de novo encerra; R descarta a tomada e recomeça (ela vai para `originais/descartadas/`, nada é apagado). Cada tomada sai como `originais/parte1-tN.mkv` com um `parte1-tN.inicio` ao lado.
5. **Apare o aquecimento** de cada tomada escolhida. Todo o trabalho seguinte usa a tomada aparada:
   ```bash
   python3 "${CLAUDE_PLUGIN_ROOT}/skills/gravar/scripts/aparar_tomada.py" originais/parte1-t2.mkv trabalho/<slug>/parte1.mkv
   ```
6. **Confira a fala contra o roteiro** com o `/prova` (`conferir_fala.py`) antes de montar: palavra trocada num termo `**obrigatório**` é motivo para regravar.
7. Siga para a montagem: `/tela-verde` ou `/videoaula` (recorte da pessoa), `/legenda`, `/video-animado`.

## Regravar a narração sem refazer a animação
Quando a cena já está animada sobre a tomada antiga e a pessoa regrava (texto ajustado, entonação melhor):
1. Transcreva as duas tomadas (`transcribe.py`).
2. Case as palavras:
   ```bash
   python3 "${CLAUDE_PLUGIN_ROOT}/scripts/casar_tomadas.py" antiga.transcript.json nova.transcript.json --cortar-pausas 0.9 --out trabalho/<slug>/mapa.json
   ```
   Leia o resumo: `sem_par` são palavras que saíram do texto; `novas` são trechos que a cena antiga não cobre e pedem animação nova. Abaixo de 60% de palavras casadas o script avisa: o texto mudou demais, refaça a cena.
3. Na cena Manim, herde da antiga com o mapa: `class CenaB(Remapeada, CenaA): MAPA = Remapeada.ler("mapa.json"); DUR = <dur_nova>` (`skills/videoaula/templates/base_cenas.py`). Os `at(t)` antigos continuam valendo; o conteúdo novo entra com `novo(t)`.
4. Gravação de tela usada na cena é reescalada trecho a trecho pelo mesmo mapa. Renderize em baixa e confira as entradas contra a fala antes do render final.

## Ajustes
- **Chiado entre as frases** depois do redutor de ruído: `normalizar_audio.py ENTRADA SAIDA --limpar voz`. Zumbido ou ar-condicionado: `--limpar sala`. Peça para a pessoa ouvir um trecho antes e depois.
- **Mancha clara junto do headset** depois do recorte por IA (a parede aparece no vão entre o arco e a cabeça): `skills/videoaula/scripts/matte_vao.py`, sempre com `--conferir` num quadro antes de processar a tomada.
- **Voz baixa**: `--ganho 6` no teleprompter (dB aplicados na gravação, com limitador).
- **Câmera errada ou outra resolução**: `--camera /dev/video2 --tamanho 1920x1080` (`v4l2-ctl --list-devices`).
- **Texto rápido ou lento demais**: `--pps` no início; ↑ e ↓ durante a leitura. A velocidade é fixa, não acompanha a voz: ensaie até a pessoa ler sem correr.

## Regras
- O teleprompter não lê para a pessoa nem escolhe a tomada: quem decide se ficou bom é quem gravou.
- Nunca apague tomada. Descartadas ficam em `descartadas/`; a limpeza é decisão do usuário.
- Não mande teclas para a janela nem encerre a gravação por fora enquanto a pessoa fala.
- Gravação mostra o ambiente da pessoa: confira o que aparece ao fundo antes de usar o vídeo (ver privacidade nas convenções).
- Linha de leitura fica no alto de propósito, perto da câmera; não mova o texto para o centro da tela.
