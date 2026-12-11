# AMD — interfaces avaliadas

| Interface | Disponibilidade | Leitura | Escrita | Decisão |
|---|---|---|---|---|
| **ADL SDK** (`atiadlxx.dll`) | instalada com o driver AMD (inclusive GPUs integradas) | `ADL2_New_QueryPMLogData_Get`: clocks, temperaturas (edge, junction/hotspot, memória, SoC, CPU em APUs), potência, atividade, ventoinha, status de throttling | Overdrive (OD8) legado, substituído pela ADLX | **Implementada somente leitura** (`AdlBridge.cs`) |
| **ADLX** (`amdadlx64.dll`) | drivers Adrenalin recentes | telemetria | ajuste manual de GPU/VRAM/energia/ventoinha | Não implementada: API C++ baseada em interfaces (vtables); ajuste fica no **AMD Software: Adrenalin** (EXTERNAL TOOL REQUIRED), que já salva/restaura perfis e reverte após travamentos |
| **Ryzen Master Monitoring SDK** | requer Ryzen Master instalado | telemetria da CPU | não (o SDK é só de monitoramento) | Não implementado; PBO/Curve Optimizer/PPT/TDC/EDC: BIOS ou Ryzen Master |

Validação em hardware real (Ryzen 5 5625U, Radeon integrada): a ponte retornou clock da GPU, temperatura edge, temperatura da CPU, clock da CPU, tensões e potência total do APU via PMLog, sem drivers adicionais.

Índices de sensores usados (enum `ADL_PMLOG_SENSORS` do `adl_defines.h`): 1 GFXCLK, 2 MEMCLK, 8 TEMPERATURE_EDGE, 9 TEMPERATURE_MEM, 14 FAN_RPM, 15 FAN_PERCENTAGE, 19 INFO_ACTIVITY_GFX, 23 ASIC_POWER, 27 TEMPERATURE_HOTSPOT, 32 TEMPERATURE_CPU, 34 CLK_CPUCLK, 35 THROTTLER_STATUS. Só valores com o campo `supported` = 1 são exibidos.
