# Intel — interfaces avaliadas

| Interface | Disponibilidade | Leitura | Escrita | Decisão |
|---|---|---|---|---|
| **Intel Graphics Control Library (IGCL)** (`ControlLib.dll`) | instalada com drivers Intel Arc/Xe recentes | telemetria de energia/temperatura/frequência (`ctlPowerTelemetryGet`) | overclock Arc (`ctlOverclockGpuFrequencyOffsetSet`, `...VoltageOffsetSet`, `...PowerLimitSet`, `...TemperatureLimitSet`) | **Não implementada nesta entrega**: estruturas extensas e versionadas, sem hardware Intel Arc para validar. Ajuste via **Intel Graphics Software** (EXTERNAL TOOL REQUIRED); uso e VRAM via contadores de GPU do Windows. |
| **Intel XTU** | aplicativo da Intel | sim (interface própria) | multiplicadores, PL1/PL2, undervolt (quando a plataforma permite) | Sem API pública documentada para integração → EXTERNAL TOOL REQUIRED ou BIOS REQUIRED |
| **MSRs / RAPL** | exigem driver de kernel | — | — | **Rejeitado**: drivers de acesso direto ao hardware (ex.: WinRing0) são vetores conhecidos de vulnerabilidade |

O Windows expõe, sem drivers adicionais: frequência efetiva e limitação por firmware (contadores *Processor Information*) e, quando o firmware publica, potência RAPL via *Energy Meter*. O motor usa essas fontes e o HWiNFO (opcional) para temperatura.

Processadores Intel de 13ª/14ª geração: a ferramenta recomenda BIOS com microcódigo 0x12B ou mais recente e o perfil "Intel Default Settings" (orientação oficial da Intel sobre instabilidade por *Vmin Shift*).
