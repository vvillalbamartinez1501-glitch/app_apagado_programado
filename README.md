# Apagado automático por inactividad

Aplicación para Windows que **apaga el equipo cuando las carpetas que eliges dejan de modificarse**.
Pensada para dejar trabajando a un agente de IA (Claude Code, Copilot, Antigravity…) e irte:
cuando la IA termina y deja de tocar archivos, el equipo se apaga solo.

## Descarga y uso

1. Descarga `ApagadoAutomatico.exe` desde la sección **Releases** del repositorio.
2. Ábrelo. Como el ejecutable no está firmado, Windows SmartScreen puede avisar:
   pulsa *Más información → Ejecutar de todas formas*.
3. Añade las carpetas que va a editar la IA (botón **Añadir…** o arrastrándolas a la lista).
4. Ajusta los tiempos y pulsa **Iniciar vigilancia**.

> La primera vez, prueba con la acción **Simulación** y una inactividad de 1 minuto.

## Ajustes

| Ajuste | Qué hace |
|---|---|
| Inactividad para apagar | Minutos seguidos sin cambios para considerar que la IA ha terminado. |
| Tiempo mínimo | Nunca actúa antes de este tiempo desde que pulsas Iniciar. |
| Tiempo máximo | Actúa sí o sí al llegar a este tiempo (0 = sin límite). |
| Cuenta atrás de aviso | Segundos de aviso, con botón para cancelar, antes de actuar. |
| Acción | Apagar, reiniciar, suspender, hibernar o simulación. |
| Forzar cierre | Cierra los programas sin esperar a que guarden. |
| No contar hasta el primer cambio | El contador no arranca hasta que la IA modifica algo. |
| Cancelar aviso si hay cambios | Si se detectan cambios durante la cuenta atrás, se cancela y sigue vigilando. |
| Impedir suspensión | Evita que Windows se suspenda solo mientras vigila. |
| Ignorar | Carpetas o archivos cuyos cambios no cuentan (`.git`, `Library`, `*.tmp`…). |

La configuración se guarda en `%APPDATA%\ApagadoAutomatico\config.json` y el historial en
`%APPDATA%\ApagadoAutomatico\registro.log`.

## Desarrollo

```
src/ApagadoAutomatico.ps1   Aplicación (PowerShell + Windows Forms)
launcher/Program.cs         Lanzador .exe que incrusta y ejecuta el script
assets/icono.ico            Icono del ejecutable
build.ps1                   Compila dist/ApagadoAutomatico.exe
ejecutar-desde-codigo.cmd   Lanza la app desde el código, sin compilar
```

No necesita instalar nada: usa Windows PowerShell 5.1 y el compilador de .NET Framework que trae Windows.

- **Probar cambios:** doble clic en `ejecutar-desde-codigo.cmd`.
- **Generar el .exe:**
  ```powershell
  powershell -ExecutionPolicy Bypass -File .\build.ps1
  ```
- Guarda `src/ApagadoAutomatico.ps1` en **UTF-8 con BOM**; si no, Windows PowerShell 5.1 muestra mal las tildes.
- La versión del ejecutable está en `launcher/Program.cs` (`AssemblyVersion`).
