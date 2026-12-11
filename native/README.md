# Pontes nativas (C#)

Arquivos `.cs` compilados **em tempo de execução** pelo próprio Windows PowerShell 5.1 (`Add-Type`, compilador C# do .NET Framework incluído no Windows). Não há executáveis pré-compilados, instaladores, drivers ou downloads. O PowerShell continua sendo o orquestrador; as pontes apenas expõem chamadas P/Invoke a DLLs **oficiais já instaladas pelos drivers**.

| Arquivo | DLL / recurso | Uso | Validação nesta entrega |
|---|---|---|---|
| `NVIDIA/NvmlBridge.cs` | `nvml.dll` (driver NVIDIA) | leitura e escrita documentadas da NVML | compilação e detecção de ausência testadas; **sem GPU NVIDIA na máquina de desenvolvimento** |
| `AMD/AdlBridge.cs` | `atiadlxx.dll` (driver AMD) | telemetria (somente leitura) | **validado em hardware real** (Radeon Vega integrada / Ryzen 5 5625U) |
| `Common/HwInfoReader.cs` | memória compartilhada `Global\HWiNFO_SENS_SM2` | sensores do HWiNFO (somente leitura) | compilação e detecção de ausência testadas |
| `Common/StressKernels.cs` | nenhuma | carga de CPU com verificação de resultados e teste de padrões de RAM | testado (execuções curtas) |

Regras: nenhum acesso a portas de E/S, MSRs, SMBus ou memória física; nenhum driver de kernel (ex.: WinRing0); nenhuma função de tensão.

Notas de pesquisa por fabricante: [NVIDIA](NVIDIA/README.md) · [AMD](AMD/README.md) · [Intel](Intel/README.md).
