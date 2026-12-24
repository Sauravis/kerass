# Ejecuta un recopilador con un límite de tiempo, para que un bloqueo no detenga a los demás.

Set-StrictMode -Version 2.0

function Invoke-KerassCollector {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ModulePath,
        [Parameter(Mandatory = $true)][string]$FunctionName,
        [hashtable]$Parameters = @{},
        # Comprobación que se marcará como fallida si el recopilador no termina.
        [Parameter(Mandatory = $true)][string]$CheckId,
        [string]$Target = 'all',
        [Parameter(Mandatory = $true)][double]$TimeoutSeconds
    )

    # Un segundo motor de PowerShell dentro del mismo proceso (runspace).
    # Es más ligero que abrir otro powershell.exe y se puede abandonar si se bloquea.
    $engine = [System.Management.Automation.PowerShell]::Create()
    $finished = $false
    try {
        [void]$engine.AddScript({
                param($ModulePath, $FunctionName, $Parameters)
                $ErrorActionPreference = 'Stop'
                Import-Module -Name $ModulePath
                # '&' llama a una función por su nombre. El nombre lo fija el agente, nunca la configuración.
                & $FunctionName @Parameters
            }).AddArgument($ModulePath).AddArgument($FunctionName).AddArgument($Parameters)

        $pending = $engine.BeginInvoke()
        $finished = $pending.AsyncWaitHandle.WaitOne([int]($TimeoutSeconds * 1000))
        if (-not $finished) {
            # BeginStop pide la parada sin esperar: Stop() podría quedarse bloqueado también.
            [void]$engine.BeginStop($null, $null)
            return @{ id = $CheckId; target = $Target; status = 'timeout'; error_code = 'COLLECTOR_TIMEOUT' }
        }
        return $engine.EndInvoke($pending)
    }
    catch {
        # Solo el tipo de error: el mensaje puede contener rutas personales.
        Write-Verbose "El recopilador $FunctionName ha fallado: $($_.Exception.GetType().Name)"
        return @{ id = $CheckId; target = $Target; status = 'error'; error_code = 'COLLECTOR_FAILED' }
    }
    finally {
        # Liberar un motor que sigue bloqueado también podría bloquear; termina con el proceso.
        if ($finished) { $engine.Dispose() }
    }
}

Export-ModuleMember -Function Invoke-KerassCollector
