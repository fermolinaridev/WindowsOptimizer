# Windows Gaming Optimizer

Ferramenta de linha de comando (PowerShell + Batch) para **diagnosticar e otimizar o Windows 10 e 11 para jogos**, com foco em desempenho real, FPS mínimos (1% lows), consistência de frametime e latência — sem sacrificar estabilidade, segurança ou reversibilidade.

- Sem interface gráfica, sem instalação, sem dependências externas (somente Windows PowerShell 5.1, já incluído no Windows).
- Cada alteração é **justificada**, **classificada por nível de evidência**, **aplicada somente quando compatível com o hardware**, **validada** e **reversível** (ou explicitamente marcada como não reversível, com confirmação).
- Não inventa números: apenas **dados medidos** são apresentados (snapshots do sistema e capturas PresentMon/CapFrameX).

> **Qualidade acima de quantidade.** Esta ferramenta aplica poucos ajustes, todos com base documentada. Uma lista dos "tweaks" populares que foram **rejeitados de propósito** (e por quê) está em [O que esta ferramenta NÃO faz](#o-que-esta-ferramenta-não-faz).

---

## Sumário

1. [Início rápido](#início-rápido)
2. [Requisitos](#requisitos)
3. [Menu principal](#menu-principal)
4. [Perfis](#perfis)
5. [Catálogo de otimizações](#catálogo-de-otimizações)
6. [Regras por hardware](#regras-por-hardware)
7. [Rede e latência](#rede-e-latência)
8. [Windows Debloat](#windows-debloat)
9. [GPU](#gpu)
10. [Memória e armazenamento](#memória-e-armazenamento)
11. [Backup, logs e restauração](#backup-logs-e-restauração)
12. [Benchmark e comparação de resultados](#benchmark-e-comparação-de-resultados)
13. [O que esta ferramenta NÃO faz](#o-que-esta-ferramenta-não-faz)
14. [Estrutura do projeto](#estrutura-do-projeto)
15. [Testes](#testes)
16. [Como adicionar uma otimização](#como-adicionar-uma-otimização)
17. [Solução de problemas](#solução-de-problemas)
18. [Referências oficiais](#referências-oficiais)

---

## Início rápido

1. Baixe/clone a pasta em um local fixo (ex.: `C:\Ferramentas\WindowsOptimizer`).
2. Dê um duplo clique em **`WindowsOptimizer.bat`** e aceite o UAC (a ferramenta pede privilégios de administrador automaticamente).
3. Recomendado na primeira vez:
   - **[01] Diagnóstico completo** – entende o seu sistema e gera relatório (nada é alterado).
   - **[16] Simular otimizações** – mostra exatamente cada valor que seria alterado (`atual -> novo`), sem alterar nada.
   - **[02] Otimização automática recomendada** – aplica o perfil adequado ao seu hardware.
4. Reinicie quando solicitado. Para desfazer: **[14] Restaurar configurações originais**.

### Uso pela linha de comando

```bat
WindowsOptimizer.bat                                 :: menu interativo (padrão)
WindowsOptimizer.bat -Action Diagnose                :: diagnóstico completo
WindowsOptimizer.bat -Action Gaming -DryRun          :: simula o perfil Gaming
WindowsOptimizer.bat -Action Recommended             :: aplica o perfil recomendado
WindowsOptimizer.bat -Action ListOptimizations       :: catálogo + estado atual de cada item
WindowsOptimizer.bat -Action Snapshot                :: coleta métricas medidas (antes/depois)
WindowsOptimizer.bat -Action Restore                 :: menu de restauração
WindowsOptimizer.bat --no-elevate -Action Diagnose   :: sem administrador (somente leitura/simulação)
```

Ações disponíveis: `Menu`, `Diagnose`, `Recommended`, `Balanced`, `Gaming`, `Competitive`, `Restore`, `Snapshot`, `ListOptimizations`.
Opções: `-DryRun` (simulação) e `-NonInteractive` (toda pergunta é respondida como **não**).

> O `.bat` usa `-ExecutionPolicy Bypass` **apenas para o próprio processo**. A política de execução do sistema não é alterada.

---

## Requisitos

| Item | Requisito |
|---|---|
| Sistema | Windows 10 1809 (build 17763) ou superior; Windows 11 (qualquer versão) |
| PowerShell | Windows PowerShell 5.1 (incluído no Windows) |
| Privilégios | Administrador para aplicar alterações; diagnóstico e simulação funcionam sem |
| Dependências | Nenhuma. PresentMon/CapFrameX são opcionais (apenas para importar capturas) |
| Hardware | Intel, AMD e NVIDIA (CPU e GPU); Ethernet, Wi-Fi; NVMe, SSD SATA e HDD |

---

## Menu principal

| Opção | Descrição |
|---|---|
| **[01] Diagnóstico completo** | Hardware, SO, métricas medidas (RAM, CPU em repouso, processos, serviços, inicialização, disco, latência/jitter/perda, energia), análises de CPU/GPU/RAM/disco/rede/serviços e estado de todas as otimizações. Salva snapshot, relatório `.md` e transcrição `.txt` em `logs/`. |
| **[02] Otimização automática recomendada** | Escolhe o perfil conforme o hardware (Gaming para desktop e notebook; Balanced para máquinas virtuais) e explica o motivo. Nunca escolhe Competitive sozinho. |
| **[03] Perfil Gaming** / **[04] Perfil Competitive** | Aplicam os perfis descritos abaixo. Oferecem snapshot antes/depois. |
| **[05] Otimização de internet** | Diagnóstico de latência/jitter/perda; análise TCP/IP, RSS, energia do adaptador, QoS e gargalos; otimização com **teste antes e depois**; benchmark e escolha de DNS; limpeza do cache DNS. |
| **[06] CPU e energia** | Análise do plano de energia, uso de CPU em repouso, processos e fontes conhecidas de stutter; aplicação dos ajustes; análise de serviços; serviços de terceiros → Manual. |
| **[07] GPU** | Análise por fabricante, driver/WDDM, HAGS, gravação em segundo plano, cache de shaders (somente leitura), GPU preferencial por jogo e instruções do painel do fabricante. |
| **[08] Memória RAM** | Consumo, pressão de memória, paginação, compressão, módulos (canal único, XMP/EXPO) e processos que mais consomem. |
| **[09] Armazenamento** | Tipo e saúde dos discos, espaço livre, TRIM, otimização agendada, limpeza segura de temporários, ReTrim/desfragmentação sob demanda. |
| **[10] Windows Debloat** | Lista o que foi encontrado **antes** de remover qualquer coisa; aplicativos, sugestões, anúncios, widgets, telemetria, Copilot, Recall, tarefas e OneDrive. |
| **[11] Programas de inicialização** | Lista e ativa/desativa itens (mesmo mecanismo do Gerenciador de Tarefas), inclusive apps da Store. |
| **[12] Otimização personalizada** | Todas as otimizações, com estado atual, detalhes (`D<n>`), simulação (`S`) e aplicação (`A`). |
| **[13] Comparar resultados** | Snapshots do sistema e capturas PresentMon/CapFrameX (FPS médio, 1%/0,1% lows, frametime, stutter, CPU-bound × GPU-bound). |
| **[14] Restaurar** | Reverte uma sessão ou todas (com simulação prévia opcional) e abre a Restauração do Sistema. |
| **[15] Logs** | Lista logs, relatórios e transcrições; exibe no console ou abre no Bloco de Notas. |
| **[16] Simular** | Executa qualquer perfil ou seleção personalizada em modo simulação. |

Estados exibidos durante a execução: **SUCCESS** (aplicado e validado), **SKIPPED** (já aplicado, não aplicável, não confirmado ou bloqueado por dependência), **WARNING** (aplicado, mas validação depende de reinício ou ficou parcial), **ERROR** (falhou; registrado e dependentes bloqueados) e **SIMULATED** (modo simulação).

---

## Perfis

Nenhum perfil desativa recursos de segurança (Defender, Firewall, SmartScreen, VBS/HVCI, mitigações de CPU, UAC) nem Windows Update. Perfis são cumulativos: **Balanced ⊂ Gaming ⊂ Competitive** (verificado pelos testes). Itens não totalmente reversíveis **nunca** fazem parte de perfis.

| Otimização | Balanced | Gaming | Competitive |
|---|:-:|:-:|:-:|
| Modo de Jogo ativado (`perf.gamemode`) | ✔ | ✔ | ✔ |
| Gravação contínua da Game Bar desativada (`gpu.game-dvr-background`) | ✔ | ✔ | ✔ |
| Compressão de memória (restaura padrão) (`mem.compression-default`) | ✔ | ✔ | ✔ |
| Paginação gerenciada pelo sistema, se desativada/pequena (`mem.pagefile-system-managed`) | ✔ | ✔ | ✔ |
| TRIM (`storage.trim`) e otimização agendada (`storage.scheduled-optimize`) | ✔ | ✔ | ✔ |
| TCP auto-tuning Normal (`net.autotuning-normal`) e RSS (`net.rss-enable`) | ✔ | ✔ | ✔ |
| Sugestões e publicidade do Windows (`debloat.suggestions`, `debloat.ads`) | ✔ | ✔ | ✔ |
| Plano de energia de desempenho — só desktops elegíveis (`power.plan`) | | ✔ | ✔ |
| PCIe ASPM e suspensão USB desligados **na tomada** (`power.pcie-aspm-ac`, `power.usb-suspend-ac`) | | ✔ | ✔ |
| HDD não desliga na tomada — só com HDD (`power.disk-idle-ac`) | | ✔ | ✔ |
| HAGS — só GPU/driver compatíveis (`gpu.hags`) | | ✔ | ✔ |
| Otimizações para jogos em janela — Windows 11 (`gpu.windowed-optimizations`) | | ✔ | ✔ |
| Ethernet sem desligamento por energia (`net.adapter-power-saving`) | | ✔ | ✔ |
| Widgets e tarefas de telemetria/CEIP (`debloat.widgets`, `debloat.telemetry-tasks`) | | ✔ | ✔ |
| Apps da Store em segundo plano bloqueados (`perf.background-apps`) | | | ✔ |
| Efeitos visuais reduzidos (`perf.visual-effects`) | | | ✔ |
| Energy Efficient Ethernet desativado (`net.eee-off`) | | | ✔ |
| Pesquisa web do Iniciar e histórico de atividades (`debloat.web-search`, `debloat.activity-history`) | | | ✔ |
| **Experimental:** core parking mínimo 100% na tomada (`power.core-parking-ac`) | | | ✔* |
| **Experimental:** captura da Game Bar desativada (`gpu.game-dvr-capture-off`) | | | ✔* |

\* Itens experimentais pedem confirmação individual mesmo dentro do perfil.

**CUSTOM** (opção [12]) mostra todas as otimizações, incluindo as que não pertencem a nenhum perfil: limpeza de temporários (irreversível), Interrupt Moderation (experimental), telemetria por política, Copilot, Recall, IA do Paint/Bloco de Notas, Avaliador de Compatibilidade (experimental) e OneDrive.

---

## Catálogo de otimizações

Níveis de evidência:

- **Comprovada** — documentada pela Microsoft/fabricante, com efeito objetivo.
- **Recomendada** — baseada em documentação oficial; o benefício depende do cenário.
- **Experimental** — ganho não garantido; exige confirmação e deve ser medido.

| Id | O que faz | Por que | Evidência | Reversível |
|---|---|---|---|---|
| `power.plan` | Duplica o plano **Alto desempenho** como "Windows Optimizer - Desempenho" e o ativa (original intacto) | Menor latência de transição de estados de CPU em desktops | Recomendada | Total |
| `power.pcie-aspm-ac` | Link State Power Management = Off (somente AC) | Saída de L0s/L1 adiciona latência a GPU/NVMe | Recomendada | Total |
| `power.usb-suspend-ac` | Suspensão seletiva USB = Off (somente AC) | Evita atraso/desconexão de periféricos após ociosidade | Recomendada | Total |
| `power.disk-idle-ac` | HDD nunca desliga na tomada (só se houver HDD) | Spin-up de HDD causa travamentos longos | Comprovada | Total |
| `power.core-parking-ac` | CPMINCORES = 100% (AC), só CPU homogênea de desktop | Pode reduzir latência de despertar núcleos | Experimental | Total |
| `perf.gamemode` | Garante `AutoGameModeEnabled = 1` | Bloqueia instalação de drivers/notificações do WU durante jogo; exigido por X3D | Comprovada | Total |
| `perf.background-apps` | Bloqueia apps UWP em segundo plano | Menos despertares; Win32 não é afetado | Recomendada | Total |
| `perf.visual-effects` | Desliga animações, Aero Peek e transparência | Menos trabalho do DWM (relevante em iGPU) | Recomendada | Total |
| `gpu.hags` | `HwSchMode = 2` (GPU/driver compatíveis) | Menos overhead de CPU; requisito do DLSS FG | Recomendada | Total |
| `gpu.windowed-optimizations` | `SwapEffectUpgradeEnable=1` (preserva outras opções) | Flip model em DX10/11 em janela: menor latência, VRR, Auto HDR | Comprovada | Total |
| `gpu.game-dvr-background` | Desliga "Gravar o que aconteceu" | Encoder + disco ativos o jogo todo | Comprovada | Total |
| `gpu.game-dvr-capture-off` | Desliga captura da Game Bar (mantém a Game Bar) | Remove ganchos de captura | Experimental | Total |
| `mem.compression-default` | Reativa compressão de memória se desligada | Desligar aumenta paginação/stutter | Comprovada | Total |
| `mem.pagefile-system-managed` | Paginação automática se desativada ou < 4 GB | Evita falhas por falta de commit | Comprovada | Total |
| `storage.trim` | Habilita TRIM se desabilitado | Desempenho e vida útil do SSD | Comprovada | Total |
| `storage.scheduled-optimize` | Reativa tarefa "Otimizar unidades" | ReTrim em SSD, desfragmentação só em HDD | Comprovada | Total |
| `storage.cleanup-temp` | Remove temporários antigos, WER, miniaturas, cache de Otimização de Entrega | Espaço livre sem tocar em arquivos pessoais/shaders | Comprovada | **Não** |
| `net.autotuning-normal` | Auto-tuning TCP = Normal se alterado | Restringir só reduz vazão | Comprovada | Total |
| `net.rss-enable` | RSS global e no adaptador | Distribui processamento de rede entre núcleos | Comprovada | Total |
| `net.adapter-power-saving` | Ethernet: não desligar para economizar energia | Evita quedas/picos após ociosidade | Recomendada | Total |
| `net.eee-off` | Ethernet: EEE/Green Ethernet = Off | Latência de despertar do link; quedas em alguns switches | Recomendada | Total |
| `net.interrupt-moderation-off` | Ethernet: Interrupt Moderation = Off (≥ 8 threads) | Menor latência, mais interrupções | Experimental | Total |
| `debloat.suggestions` | Sugestões, dicas e instalação silenciosa de apps | Interrompe downloads promocionais em segundo plano | Comprovada | Total |
| `debloat.ads` | ID de publicidade, experiências personalizadas, anúncios no Explorer/tela de bloqueio | Remove publicidade do sistema | Comprovada | Total |
| `debloat.web-search` | Pesquisa do Iniciar só local | Sem consultas Bing a cada tecla | Comprovada | Total |
| `debloat.widgets` | Política de Widgets / Notícias e Interesses | WebView em segundo plano | Comprovada | Total |
| `debloat.telemetry` | `AllowTelemetry` no mínimo suportado pela edição (1 Home/Pro, 0 Enterprise/Education) | Somente mecanismo suportado; **bloqueado em Windows Insider** | Comprovada | Total |
| `debloat.activity-history` | Histórico de atividades desativado | Recurso sem uso | Comprovada | Total |
| `debloat.copilot` | Política do Copilot e botão da barra | Para quem não usa | Comprovada | Total |
| `debloat.recall` | Recall e Click to Do desativados (24H2+) | Capturas periódicas em segundo plano | Comprovada | Total |
| `debloat.ai-apps` | IA do Paint e do Bloco de Notas | Para quem não usa | Recomendada | Total |
| `debloat.telemetry-tasks` | Tarefas CEIP/coleta/feedback | Coletas periódicas sem função essencial | Recomendada | Total |
| `debloat.compat-appraiser` | Tarefa do Avaliador de Compatibilidade | Picos de CPU/disco; pode atrasar avaliação de feature updates | Experimental | Total |
| `debloat.onedrive-autostart` | OneDrive não inicia com o Windows | Sincronização durante jogos | Comprovada | Total |
| `debloat.onedrive-uninstall` | Desinstala o OneDrive (bloqueado se pastas estiverem redirecionadas) | Para quem não usa | Comprovada | **Parcial** |

Use **[12] → `D<n>`** para ver a justificativa completa e a referência de cada item.

---

## Regras por hardware

A ferramenta detecta automaticamente SO/build, CPU (incluindo **arquitetura híbrida P/E** e **número de domínios de cache L3** via `GetSystemCpuSetInformation`), GPU(s) e versão WDDM, RAM (módulos, velocidade), chassi/bateria/**Modern Standby** (`CallNtPowerInformation`), discos (NVMe/SATA/HDD/USB) e rede (adaptador ativo, Wi-Fi/Ethernet/VPN, IPv6). Ajustes incompatíveis aparecem como **N/A com o motivo**.

| Situação | Comportamento |
|---|---|
| Notebook | Mantém plano Equilibrado; ajustes de energia apenas **em tomada (AC)**; instrução para o modo "Melhor desempenho". Sem core parking. |
| Modern Standby (S0) | Mantém Equilibrado (único plano suportado pela Microsoft nesses sistemas). |
| Ryzen X3D com dois CCDs | Mantém Equilibrado + Modo de Jogo + Game Bar (exigidos pelo driver AMD 3D V-Cache Performance Optimizer). Sem core parking. |
| CPU híbrida Intel (P/E-cores) | Nunca altera estacionamento de núcleos (Thread Director depende dele). |
| GPU sem suporte a HAGS / driver < WDDM 2.7 / build < 19041 | HAGS não é aplicado. |
| Windows 10 | Itens exclusivos do Windows 11 (janela/flip, IA) ficam N/A; Widgets usa a política do Windows 10. |
| Windows Insider | Telemetria não é reduzida (Insider exige dados opcionais). |
| Adaptador VPN/virtual ativo | Nenhuma alteração de rede/DNS. |
| Wi-Fi | Ajustes exclusivos de Ethernet ficam N/A; análise de sinal/banda. |
| Sem HDD / sem SSD | Ajustes de HDD/TRIM ficam N/A. Pendrives/discos USB são ignorados. |
| Máquina virtual | Perfil Balanced recomendado; ajustes de energia/PCIe/USB N/A. |
| Computador em domínio | DNS não é alterado. |

---

## Rede e latência

- **Diagnóstico**: ping ICMP (padrão 30 pacotes) ao gateway e a destinos públicos configuráveis, com **média, mín., máx., jitter** (média das diferenças absolutas entre RTTs consecutivos, como na RFC 3550) e **perda**. Resolução DNS medida sem cache local.
- **Antes/depois**: a opção [05] → [3] mede, aplica somente o que você escolher e mede de novo, exibindo a comparação.
- **DNS**: benchmark (mediana de várias consultas diretas a cada servidor) entre o DNS atual, Cloudflare, Google, Quad9 e OpenDNS (`config/settings.json`). Só aplica se você escolher; IPv6 só é configurado quando há IPv6 global. Reverte para DHCP ou para os servidores estáticos originais. O DNS afeta o início de conexões, **não** o ping dentro da partida.
- **Gargalos detectados**: link Ethernet negociado a 10/100 Mbps, sinal Wi-Fi fraco, Wi-Fi em 2,4 GHz, VPN ativa, auto-tuning restringido, velocidade/duplex fixos, jumbo frames.
- **QoS**: as políticas locais são listadas. A ferramenta explica que o QoS do Windows só marca tráfego de saída e que o combate real ao bufferbloat é SQM no roteador.

Alterações de adaptador (EEE, Interrupt Moderation, RSS) **reiniciam o adaptador** por alguns segundos.

---

## Windows Debloat

1. **Inventário primeiro**: a opção [10] → [4] lista aplicativos removíveis encontrados, tarefas avaliadas, estado do OneDrive e das configurações — sem alterar nada.
2. **Aplicativos** (`config/debloat.json`): categorias Promocional, Terceiros, IA e Opcional. Itens pré-selecionados são apenas os claramente promocionais; os "opcionais" (Clima, To Do, Outlook, Teams, Phone Link, Spotify…) precisam ser marcados por você.
3. **Remoção**: somente para o usuário atual por padrão (reversível enquanto o pacote existir no sistema; senão, o relatório traz o link da Store). Remover o pacote **provisionado** exige uma segunda confirmação explícita (`SIM`) por não ser revertido automaticamente.
4. **Lista de proteção** (`config/protected.json`), verificada em código antes de qualquer remoção e validada pelos testes: Microsoft Store, Xbox App, Xbox Identity/Game Bar/TCUI, **Gaming Services**, runtimes **VCLibs/.NET/UI.Xaml/WindowsAppRuntime**, App Installer (winget), Segurança do Windows, codecs, Edge/WebView, Calculadora, Fotos, Bloco de Notas, Paint, Recorte, Terminal, apps de áudio/vídeo/Bluetooth/impressão de fabricantes.
5. **Serviços nunca alterados**: Windows Update (wuauserv, UsoSvc, WaaSMedic, BITS, DoSvc), Defender, Firewall (mpssvc/BFE), Spooler, Bluetooth, Áudio, Xbox/Gaming Services, WSL/Hyper-V/vmcompute, rede, núcleo do Windows e **todos os anticheats conhecidos** (Vanguard, EAC, BattlEye, FACEIT, ESEA, PunkBuster, nProtect, Ricochet…).

DirectX, Visual C++ Redistributable e .NET Framework **não são aplicativos removíveis** e nunca são tocados.

---

## GPU

- **Automatizado** (APIs/configurações documentadas do Windows): HAGS, otimizações para jogos em janela, gravação em segundo plano e captura da Game Bar, **GPU preferencial por jogo** (mesmo mecanismo de Configurações › Tela › Gráficos; essencial em notebooks com gráficos híbridos).
- **Somente leitura**: driver e idade, WDDM, VRAM, modo de vídeo, `nvidia-smi` (P-state, clocks, energia, link PCIe), softwares de gravação/overlay em execução e **tamanho dos caches de shader** (nunca limpos automaticamente — limpar força recompilação e causa stutter).
- **Instruções no relatório** para o que não tem interface documentada: NVIDIA (Reflex/Low Latency, gerenciamento de energia por jogo, cache de shader, G-SYNC + limite de FPS, Instant Replay), AMD (Anti-Lag/Anti-Lag 2, Chill, Enhanced Sync, FreeSync, ReLive), Intel Arc (ReBAR obrigatório, baixa latência/XeLL), Resizable BAR e atualização de drivers (a ferramenta não baixa drivers).
- **Nunca**: overclock, undervolt, alteração de limites de energia/tensão.

---

## Memória e armazenamento

**Memória** — consumo, disponível, cache standby, memória comprometida, leituras de página do disco, compressão, paginação, módulos (alerta de canal único e de possível XMP/EXPO desativado), top processos. Não há limpador de RAM, não há esvaziamento da lista standby e o arquivo de paginação nunca é desativado.

**Armazenamento** — NVMe/SATA/HDD/USB, saúde e contadores de confiabilidade (temperatura, desgaste, erros), espaço livre (alerta abaixo de 15%), TRIM, tarefa de otimização. A limpeza:
- remove apenas arquivos **com mais de 2 dias** (configurável) de `%TEMP%` e `C:\Windows\Temp`, relatórios de erro (WER), cache de miniaturas e cache de Otimização de Entrega (cmdlet oficial);
- possui uma barreira final que recusa qualquer caminho fora dessas áreas ou dentro de caches de shader (`D3DSCache`, `NVIDIA`, `AMD`…);
- ignora arquivos em uso; **não** toca em Downloads, Lixeira, Documentos ou qualquer pasta pessoal;
- é marcada como **irreversível** e exige confirmação `SIM`.

ReTrim (SSD) e análise/desfragmentação (somente HDD) ficam em [09] → [2], sob demanda e com confirmação. SSDs nunca são desfragmentados manualmente.

---

## Backup, logs e restauração

Antes de qualquer alteração real, a ferramenta:

1. Cria `backups\<aaaaMMdd_HHmmss>\` com `session.json`.
2. Salva o **baseline**: plano de energia (`.pow` exportado + lista), tipo de inicialização de todos os serviços (`services.csv`), configuração de rede (adaptadores, DNS, TCP, offload, propriedades avançadas, `ipconfig /all`), aplicativos instalados, itens de inicialização e tarefas agendadas.
3. **Tenta criar um ponto de restauração e verifica se ele realmente existe** (o limite de 1 por 24 h do Windows é suspenso temporariamente pelo valor documentado `SystemRestorePointCreationFrequency` e restaurado em seguida). Se a Proteção do Sistema estiver desligada, oferece ativá-la. Se o ponto não puder ser criado, pergunta se deve continuar (o journal continua garantindo o rollback).
4. Registra cada alteração no **`journal.json` antes de executá-la** (valor original, tipo, se a chave/valor existiam) e exporta a chave em `.reg` como segunda camada.
5. Aplica, **valida lendo o valor de volta** e marca a entrada como aplicada.

Se uma alteração falha, o erro é registrado e **otimizações dependentes não são aplicadas**. Se o backup não puder ser criado, **nada** é alterado.

**Restauração** ([14]): reverte as entradas em ordem inversa (registro, serviços, tarefas, plano de energia e configurações AC, DNS, propriedades do adaptador, RSS, auto-tuning, compressão de memória, paginação, TRIM, inicialização, reregistro de aplicativos, OneDrive). Cada entrada revertida é marcada, então executar a restauração duas vezes é seguro. Itens irreversíveis (limpeza de temporários, pacotes provisionados) geram instruções no relatório.

**Logs**: `logs\WindowsOptimizer_*.log` (cada execução), `logs\Relatorio_*.md` (resultados + ações manuais), `logs\Diagnostico_*.txt` (transcrição do diagnóstico) e `logs\snapshots\*.json`.

---

## Benchmark e comparação de resultados

### Snapshots do sistema (medidos)

RAM em uso/disponível, memória comprometida, **CPU em repouso** (10 amostras após 3 s de estabilização, com desvio-padrão), processos, serviços em execução, itens de inicialização, espaço livre, plano de energia, tempo ligado e **latência/jitter/perda**. A comparação mostra antes, depois e a diferença absoluta. Para comparar de forma justa, colete os dois snapshots em condições semelhantes (ex.: ambos ~5 minutos após o boot, com os mesmos programas abertos).

### Capturas de jogo (PresentMon / CapFrameX)

Formatos aceitos: **PresentMon 1.x CSV** (`MsBetweenPresents`), **PresentMon 2.x CSV** (`FrameTime`, `GPUBusy`…), **CapFrameX** CSV exportado ou arquivo de captura **JSON**. Quando o arquivo tem vários processos, é usado o que tem mais quadros.

Exemplo de captura com o PresentMon (consulte `--help` da sua versão):

```bat
PresentMon.exe --process_name jogo.exe --output_file antes.csv --timed 60 --terminate_after_timed
```

Métricas calculadas:

| Métrica | Definição |
|---|---|
| FPS médio | quadros ÷ tempo total |
| 1% low / 0,1% low | FPS equivalente à **média** dos 1% / 0,1% piores frametimes |
| P1 / P0,1 | FPS equivalente aos **percentis** 99 / 99,9 do frametime |
| Frametime | média, mediana, p99, p99,9, máximo e desvio-padrão (ms) |
| Stutter | quadros com frametime > **2,5 × mediana** (fator em `settings.json`), em % de quadros e % do tempo |
| Gargalo | com PresentMon 2.x: razão mediana(`GPUBusy`)/mediana(frametime) ≥ 0,9 → **GPU-bound**; ≤ 0,75 → **CPU/sistema-bound**; entre → misto |

Boas práticas: mesma cena/rota, mesmas configurações gráficas, 60 s ou mais, **3+ capturas de cada lado**. A ferramenta avisa quando a captura é curta (< 1000 quadros) ou quando as durações diferem mais de 20%.

---

## O que esta ferramenta NÃO faz

Ajustes populares em tutoriais e "otimizadores" que foram **rejeitados** por serem placebo, obsoletos, arriscados ou prejudiciais (os testes verificam automaticamente que esses termos não aparecem no código):

| Ajuste rejeitado | Motivo |
|---|---|
| `bcdedit /set useplatformclock`, `disabledynamictick`, `tscsyncpolicy` (HPET/timers) | O Windows moderno usa TSC invariável; forçar HPET aumenta o custo de leitura do timer. Alterações de boot sem necessidade comprovada. |
| Desativar mitigações Spectre/Meltdown (`FeatureSettingsOverride`) | Remove proteções de segurança do processador. |
| Desativar Defender, Firewall, SmartScreen, UAC, VBS/HVCI | Segurança. A Microsoft documenta que jogadores *podem* desativar a Integridade de Memória/VMP por conta própria; é uma decisão consciente do usuário, nunca automática. |
| `Win32PrioritySeparation`, `SystemResponsiveness`, `NetworkThrottlingIndex`, chaves MMCSS "Games" | Sem efeito mensurável em jogos atuais; `NetworkThrottlingIndex` só afeta o processamento de pacotes com MMCSS ativo. |
| `TcpAckFrequency` / `TCPNoDelay` (Nagle) | Só afeta TCP; a maioria dos jogos usa UDP, e os que usam TCP já definem `TCP_NODELAY`. |
| Alterar MTU | 1500 é o correto na maioria das redes; MTU errado causa fragmentação. |
| Desativar offloads (LSO, checksum, RSC) | Aumenta o uso de CPU para processar rede. |
| "Liberar os 20% de banda reservados" (QoS `NonBestEffortLimit`) | Mito: o limite só se aplica a tráfego marcado com prioridade. |
| Limpadores de RAM / esvaziar a lista standby periodicamente | A lista standby é cache; descartá-la piora carregamentos e causa stutter. |
| Desativar o arquivo de paginação, `DisablePagingExecutive`, `LargeSystemCache` | Instabilidade/obsoleto. |
| Desativar SysMain, Windows Search ou serviços do Windows em massa | Sem ganho comprovado em jogos e com efeitos colaterais. |
| Desativar "Otimizações de tela cheia" globalmente / desativar a Game Bar por política | O modelo flip moderno é melhor; a Game Bar/Modo de Jogo são usados pelo agendamento de Ryzen X3D. |
| Ferramentas de "timer resolution" globais (`GlobalTimerResolutionRequests`) | No Windows 11 a resolução é por processo; os jogos já solicitam a própria. |
| Plano "Desempenho Máximo" (Ultimate) | Sem ganho mensurável em jogos sobre o Alto desempenho. |
| Desativar core parking em CPUs híbridas ou X3D | Prejudica o agendamento correto de núcleos. |
| Limpar caches de shader | Força recompilação → stutter. |
| Remover Edge/WebView2, Store, Xbox, runtimes | Quebra aplicativos, jogos e a própria Store. |
| Baixar/executar scripts, drivers ou ferramentas | A ferramenta nunca baixa nada. |
| Overclock/undervolt/limites de energia | Fora do escopo seguro de automação. |

---

## Estrutura do projeto

```
WindowsOptimizer.bat        Ponto único de entrada (elevação UAC automática)
Main.ps1                    Menu, perfis e orquestração
modules/
  Core.ps1                  Estado, log, console, catálogo, motor de execução e primitivas Set-WO* com journal/validação
  Hardware.ps1              Detecção de SO, CPU (híbrida/CCD), GPU/WDDM, RAM, chassi/Modern Standby, discos, rede, segurança
  Performance.ps1           CPU, energia, Modo de Jogo, apps em segundo plano, efeitos visuais, análise de stutter
  Network.ps1               Diagnóstico (latência/jitter/perda/DNS), TCP/IP, RSS, EEE, energia do adaptador, QoS, DNS
  Debloat.ps1               Apps, sugestões, anúncios, widgets, telemetria, Copilot/Recall/IA, tarefas, OneDrive
  GPU.ps1                   HAGS, flip model, Game DVR, GPU por app, análise por fabricante, instruções
  Memory.ps1                Análise de RAM, compressão, paginação
  Storage.ps1               Discos, TRIM, otimização agendada, limpeza segura, ReTrim/desfragmentação de HDD
  Services.ps1              Programas de inicialização e análise de serviços
  Backup.ps1                Sessões, journal, baseline, ponto de restauração
  Restore.ps1               Rollback por sessão (idempotente)
  Benchmark.ps1             Snapshots, importação PresentMon/CapFrameX, métricas e comparações
config/
  profiles.json             Perfis Balanced / Gaming / Competitive
  settings.json             Destinos de ping, DNS, limiar de stutter, idade dos temporários, softwares conhecidos
  debloat.json              Apps candidatos e tarefas agendadas avaliadas
  protected.json            Apps, serviços, anticheats e itens de inicialização protegidos
backups/                    Sessões de backup (geradas em tempo de execução)
logs/                       Logs, relatórios, transcrições e snapshots
tests/
  Run-Tests.ps1             Runner próprio (sem dependências)
  WindowsOptimizer.Tests.ps1  Adaptador para Pester 3.x/4.x (incluído no Windows)
  TestCases.ps1, TestHelpers.ps1
```

Todos os `.ps1` são salvos em **UTF-8 com BOM** (necessário para acentuação correta no Windows PowerShell 5.1; verificado pelos testes).

---

## Testes

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1
```

```powershell
Invoke-Pester .\tests\WindowsOptimizer.Tests.ps1
```

Os testes são **não destrutivos**: usam uma raiz temporária para logs/backups e escrevem apenas na chave `HKCU:\Software\WindowsOptimizerTests`, removida ao final. Não exigem administrador. Cobertura:

- **Estrutura**: sintaxe de todos os scripts, codificação UTF-8 com BOM, arquivos obrigatórios, JSON válido.
- **Segurança**: nenhum comando proibido no código (bcdedit, mitigações, Defender, downloads, tweaks placebo); alterações de registro/serviços/tarefas somente via primitivas; apps essenciais e anticheats protegidos; nenhum padrão de debloat casa com a lista de proteção; primitiva recusa serviços protegidos.
- **Catálogo**: metadados completos; perfis referenciam ids válidos, são cumulativos e não contêm itens irreversíveis; experimentais exigem confirmação.
- **Regras de hardware** (com hardware simulado): plano de energia (notebook, Modern Standby, VM, X3D), core parking (híbrida, X3D), HAGS (GPU, WDDM, build), telemetria (Insider, edição), WDDM pela versão do driver; detecção real somente leitura.
- **Backup/restauração**: simulação não altera; alteração sem sessão é bloqueada; journal + rollback de DWORD/String/Binary/valor novo/chave nova; idempotência; motor (simulação, aplicação, validação, bloqueio de dependentes, reexecução sem efeito, rollback).
- **Utilitários e benchmark**: jitter/perda, percentis, 1%/0,1% lows e stutter com dados sintéticos de resultado conhecido, importação PresentMon 1.x/2.x e CapFrameX, classificação CPU/GPU-bound, segurança da limpeza.
- **Integração**: `Main.ps1` em subprocesso; **simulação completa do perfil Competitive verificando que registro, plano de energia e backups permanecem inalterados**.

Para pular os testes de integração (mais lentos): `.\tests\Run-Tests.ps1 -SkipIntegration`.

---

## Como adicionar uma otimização

Registre no módulo adequado, usando **apenas** as primitivas `Set-WO*` (que fazem journal, idempotência, simulação e validação):

```powershell
Register-WOOptimization -Id 'perf.exemplo' -Module 'Performance' `
    -Title 'Título curto' `
    -Description 'O que exatamente é alterado.' `
    -Justification 'Por que isso melhora desempenho/latência, com limites e efeitos colaterais.' `
    -Evidence 'Recomendada' -Reference 'https://learn.microsoft.com/...' `
    -Requirement { param($hw) if ($hw.Chassis.IsLaptop) { 'Motivo de não se aplicar.' } } `
    -IsApplied { param($hw) (Get-WORegistryValue 'HKCU:\...' 'Valor') -eq 1 } `
    -Apply { param($hw) Set-WORegistryValue -Path 'HKCU:\...' -Name 'Valor' -Value 1 -Type DWord | Out-Null }
```

Depois, opcionalmente, inclua o id em `config/profiles.json` e rode os testes (eles verificam metadados, perfis e termos proibidos). Para um novo tipo de alteração (além de registro, serviço, tarefa, energia, rede, memória, TRIM), crie uma primitiva em `Core.ps1` e a reversão correspondente em `Restore.ps1`.

---

## Solução de problemas

| Problema | Solução |
|---|---|
| Acentos aparecem errados | Os `.ps1` devem estar em UTF-8 **com BOM**. Se editou um arquivo, salve-o com BOM (os testes acusam). |
| "Elevação recusada" | Aceite o UAC, ou use `WindowsOptimizer.bat --no-elevate` para somente leitura/simulação. |
| "execução de scripts foi desabilitada" | Execute sempre pelo `.bat` (ele usa `-ExecutionPolicy Bypass` só no processo). Se uma GPO impõe `AllSigned`, a ferramenta não poderá rodar. |
| Ponto de restauração não criado | Ative a Proteção do Sistema na unidade C: (a ferramenta oferece) ou continue apenas com o journal. |
| Item como "N/A: Não foi possível verificar" | A leitura exigiu administrador ou um componente não está disponível; o item não é aplicado às cegas. |
| Algo ficou diferente do esperado | [14] Restaurar (sessão específica ou todas) e reinicie. Como último recurso, use o ponto de restauração do Windows ([14] → `P`). |
| Notebook esquentando | Os ajustes de energia são só para AC; reverta a sessão ou use o modo de energia "Equilibrado". |

---

## Referências oficiais

- Microsoft — Modo de Jogo: <https://support.xbox.com/help/games-apps/game-setup-and-play/use-game-mode-gaming-on-pc>
- Microsoft — Hardware-accelerated GPU scheduling: <https://devblogs.microsoft.com/directx/hardware-accelerated-gpu-scheduling/>
- Microsoft — Optimizations for windowed games: <https://devblogs.microsoft.com/directx/optimizations-for-windowed-games-in-windows-11/>
- Microsoft — Opções para otimizar o desempenho de jogos no Windows 11 (VBS/HVCI): <https://support.microsoft.com/windows/options-to-optimize-gaming-performance-in-windows-11-a255f612-2949-4373-a566-ff6f3f474613>
- Microsoft — Configurações de energia (PCIe ASPM, processador): <https://learn.microsoft.com/windows-hardware/customize/power-settings/configure-power-settings>
- Microsoft — USB Selective Suspend: <https://learn.microsoft.com/windows-hardware/drivers/usbcon/usb-selective-suspend>
- Microsoft — Modern Standby e planos de energia: <https://learn.microsoft.com/windows-hardware/design/device-experiences/modern-standby>
- Microsoft — Tamanho do arquivo de paginação: <https://learn.microsoft.com/troubleshoot/windows-client/performance/how-to-determine-the-appropriate-page-file-size-for-64-bit-versions-of-windows>
- Microsoft — MMAgent (compressão de memória): <https://learn.microsoft.com/powershell/module/mmagent/enable-mmagent>
- Microsoft — `fsutil behavior` (TRIM): <https://learn.microsoft.com/windows-server/administration/windows-commands/fsutil-behavior>
- Microsoft — `Optimize-Volume`: <https://learn.microsoft.com/powershell/module/storage/optimize-volume>
- Microsoft — Receive Side Scaling: <https://learn.microsoft.com/windows-hardware/drivers/network/introduction-to-receive-side-scaling>
- Microsoft — Problemas conhecidos de desempenho TCP/IP (auto-tuning): <https://learn.microsoft.com/troubleshoot/windows-client/networking/tcp-ip-performance-known-issues>
- Microsoft — Dados de diagnóstico (AllowTelemetry): <https://learn.microsoft.com/windows/privacy/configure-windows-diagnostic-data-in-your-organization>
- Microsoft — Políticas de Notícias e Interesses/Widgets: <https://learn.microsoft.com/windows/client-management/mdm/policy-csp-newsandinterests>
- Microsoft — Política de pesquisa (Search CSP): <https://learn.microsoft.com/windows/client-management/mdm/policy-csp-search>
- Microsoft — Gerenciar o Recall: <https://learn.microsoft.com/windows/client-management/manage-recall>
- AMD — Ryzen X3D / 3D V-Cache Performance Optimizer (requisitos: driver de chipset, Game Bar, plano Equilibrado): documentação do driver de chipset AMD.
- Intel PresentMon: <https://github.com/GameTechDev/PresentMon> · CapFrameX: <https://www.capframex.com/>

---

**Aviso**: use por sua conta e risco. A ferramenta foi projetada para ser conservadora e reversível, mas nenhuma otimização substitui drivers atualizados, refrigeração adequada e configurações corretas dentro do próprio jogo.
