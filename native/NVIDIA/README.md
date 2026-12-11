# NVIDIA — interfaces avaliadas

| Interface | Disponibilidade | Leitura | Escrita | Decisão |
|---|---|---|---|---|
| **NVML** (`nvml.dll`, `nvml.h`) | instalada com o driver (System32 em drivers DCH) | temperatura, potência, limites, clocks, utilização, VRAM, ventoinhas, motivos de redução de clock (throttle) | power limit, offsets V/F de core e memória (`nvmlDeviceSetGpcClkVfOffset` / `nvmlDeviceSetMemClkVfOffset`), travamento de clocks, velocidade/controle padrão das ventoinhas (`_v2`), limite acústico de temperatura | **Implementada** (`NvmlBridge.cs`) |
| **nvidia-smi** | instalado com o driver | mesma base da NVML | `-pl`, `-lgc/-rgc` (mesmas operações) | Não usada: a NVML direta dá códigos de erro por função (detecção real de capacidade) |
| **NVAPI** (SDK público) | `nvapi64.dll` | informações de display/driver | o SDK **público** não contém as funções de curva tensão/frequência e controle de tensão (restritas por NDA) | **Não usada** → curva V/F e undervolt por tensão = EXTERNAL TOOL REQUIRED (MSI Afterburner) |

Detecção de capacidade: cada recurso é **sondado** (ex.: `nvmlDeviceGetGpcClkMinMaxVfOffset` retornando faixa válida). Funções ausentes em drivers antigos retornam `NVML_ERROR_FUNCTION_NOT_FOUND` (13) e o recurso vira UNSUPPORTED/EXTERNAL TOOL REQUIRED. Escritas que o firmware recusa retornam `NOT_SUPPORTED` (3) ou `NO_PERMISSION` (4, executar como administrador) e são reportadas como ERROR, sem nova tentativa.

Persistência: no Windows, power limit, offsets, clocks travados e ventoinha manual definidos pela NVML **não sobrevivem a reinício/recarga do driver** — comportamento seguro por padrão. Hotspot e temperatura de junção da memória não são expostos pela NVML pública em GeForce (usar HWiNFO).

**Limitação desta entrega:** o código de escrita NVML foi escrito conforme a referência oficial, compila e trata a ausência do driver, mas **não foi executado em uma GPU NVIDIA** (a máquina de desenvolvimento tem apenas GPU AMD integrada). Valide primeiro com a opção [16]/simulação e valores pequenos.
