# Ayudas compartidas por las pruebas. No forma parte del agente.

function ConvertTo-TestHashtable {
    param($Object)
    $table = @{}
    foreach ($property in $Object.PSObject.Properties) {
        $table[$property.Name] = if ($property.Value -is [System.Management.Automation.PSCustomObject]) { ConvertTo-TestHashtable $property.Value } else { $property.Value }
    }
    return $table
}

function Test-KerassContract {
    # Devuelve los incumplimientos del contrato; nada si es correcto.
    # Es más estricto que el agente: cualquier campo inesperado cuenta como fallo.
    param($Report)

    function Compare-Field {
        param($Object, [string]$Expected, [string]$Path)
        $actual = @($Object.PSObject.Properties | ForEach-Object { $_.Name }) -join ','
        if ($actual -cne $Expected) { "$Path tiene '$actual' y se esperaba '$Expected'" }
    }
    $uuid = '\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z'

    Compare-Field $Report 'schema_version,report_id,collected_at,overall_status,agent,system,checks,findings,agent_health' 'informe'
    Compare-Field $Report.agent 'installation_id,version,runtime' 'agent'
    Compare-Field $Report.system 'os_name,os_build' 'system'
    Compare-Field $Report.agent_health 'duration_ms,queued_reports,dropped_reports' 'agent_health'
    if ($Report.schema_version -cne '1.0') { 'schema_version' }
    if ($Report.report_id -cnotmatch $uuid) { 'report_id' }
    if ($Report.agent.installation_id -cnotmatch $uuid) { 'installation_id' }
    # PowerShell 7 convierte la fecha al leer el JSON; 5.1 la deja como texto.
    if ($Report.collected_at -isnot [datetime] -and $Report.collected_at -cnotmatch '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\z') { 'collected_at' }
    if ('ok', 'warning', 'critical' -cnotcontains $Report.overall_status) { 'overall_status' }

    foreach ($check in @($Report.checks)) {
        $last = if ($check.status -ceq 'ok') { 'values' } else { 'error_code' }
        Compare-Field $check "id,target,status,$last" "check $($check.id)"
        $safe = ConvertTo-KerassSafeCheck -Check (ConvertTo-TestHashtable $check)
        # Si el filtro del agente quita o cambia algo, el informe contenía un dato no permitido.
        if ((ConvertTo-Json $safe -Depth 5 -Compress) -cne (ConvertTo-Json $check -Depth 5 -Compress)) { "contenido no permitido en $($check.id)" }
    }
    foreach ($finding in @($Report.findings)) {
        Compare-Field $finding 'rule,rule_version,target,severity' "finding $($finding.rule)"
    }
}
