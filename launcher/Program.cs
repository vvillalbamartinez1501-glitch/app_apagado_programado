// Lanzador nativo: lleva el script src\ApagadoAutomatico.ps1 incrustado como recurso
// y lo ejecuta dentro del propio proceso (sin ventana de consola ni archivos temporales).
// Se compila con build.ps1.

using System;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Text;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("Apagado automático por inactividad")]
[assembly: AssemblyDescription("Apaga el equipo cuando las carpetas vigiladas dejan de modificarse")]
[assembly: AssemblyProduct("app_apagado_programado")]
[assembly: AssemblyVersion("0.1.0.0")]
[assembly: AssemblyFileVersion("0.1.0.0")]

static class Program
{
    [STAThread]
    static int Main()
    {
        try
        {
            string script;
            using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream("ApagadoAutomatico.ps1"))
            using (StreamReader r = new StreamReader(s, Encoding.UTF8, true))
            {
                script = r.ReadToEnd();
            }

            InitialSessionState iss = InitialSessionState.CreateDefault();
            iss.ExecutionPolicy = Microsoft.PowerShell.ExecutionPolicy.Bypass;

            using (Runspace rs = RunspaceFactory.CreateRunspace(iss))
            {
                rs.ApartmentState = ApartmentState.STA;
                rs.ThreadOptions = PSThreadOptions.UseCurrentThread;
                rs.Open();
                using (PowerShell ps = PowerShell.Create())
                {
                    ps.Runspace = rs;
                    ps.AddScript(script);
                    ps.Invoke();
                }
            }
            return 0;
        }
        catch (RuntimeException)
        {
            // El propio script ya muestra el error (bloque trap).
            return 1;
        }
        catch (Exception ex)
        {
            MessageBox.Show("No se pudo iniciar la aplicación:\n\n" + ex, "Apagado automático",
                MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
