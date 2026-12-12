#Requires -PSEdition Desktop

function Get-HelperSourceVersion {
    # 도우미를 실행하지 않고 최상위 param 블록의 문자열 리터럴만 읽는다.
    $path = Join-Path $PSScriptRoot '..\src\D2SteamFixHelper.ps1'
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$parseErrors)
    if ($parseErrors.Count) {
        throw "도우미 소스에서 기본 버전을 읽지 못했습니다: $($parseErrors[0].Message)"
    }
    $parameters = @($ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'HelperVersion' })
    if ($parameters.Count -ne 1 -or $parameters[0].DefaultValue -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) {
        throw 'D2SteamFixHelper.ps1의 HelperVersion 매개변수에 기본 버전을 문자열 리터럴로 지정하세요.'
    }
    return $parameters[0].DefaultValue.Value
}

function Resolve-NormalizedVersion {
    param([string]$RawVersion = (Get-HelperSourceVersion))
    $trimmed = $RawVersion.Trim()
    if ($trimmed -match '^[vV]?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:\.(0|[1-9][0-9]*))?(?:\.(0|[1-9][0-9]*))?$') {
        $rawParts = @(
            $Matches[1],
            $Matches[2],
            $(if ($Matches[3]) { $Matches[3] } else { '0' }),
            $(if ($Matches[4]) { $Matches[4] } else { '0' })
        )
        $parts = New-Object System.Collections.Generic.List[int]
        foreach ($token in $rawParts) {
            $parsed = 0
            if (-not [int]::TryParse($token, [ref]$parsed) -or $parsed -lt 0 -or $parsed -gt 65534) {
                throw "버전 숫자는 0에서 65534 사이여야 합니다: $RawVersion"
            }
            $parts.Add($parsed)
        }
        return ($parts -join '.')
    }
    throw "올바르지 않은 버전 형식입니다: $RawVersion (예: 1.0.4 또는 1.0.4.0)"
}
