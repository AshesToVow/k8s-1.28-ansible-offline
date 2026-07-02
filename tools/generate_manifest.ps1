# 生成离线包 manifest.json（含 SHA256）
# 用法: powershell -ExecutionPolicy Bypass -File tools/generate_manifest.ps1

$Root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$RolesDir = Join-Path $Root "roles"
$ManifestPath = Join-Path $Root "manifest.json"

$patterns = @("*.tar", "*.tar.gz", "*.tgz", "*.rpm")
$files = Get-ChildItem -Path $RolesDir -Recurse -File -Include $patterns |
  Where-Object { $_.FullName -match '\\files\\' }
$binFiles = @("kubeadm", "kubectl", "kubelet") | ForEach-Object {
  $p = Join-Path $RolesDir "kube-bin\files\$_"
  if (Test-Path $p) { Get-Item $p }
}
$files = @($files) + @($binFiles) | Sort-Object FullName -Unique

$entries = foreach ($f in ($files | Sort-Object FullName)) {
  $hash = (Get-FileHash -Path $f.FullName -Algorithm SHA256).Hash.ToLower()
  $relative = $f.FullName.Substring($Root.Length + 1) -replace '\\', '/'
  [ordered]@{
    path = $relative
    size = $f.Length
    sha256 = $hash
  }
}

$manifest = [ordered]@{
  generated_at = (Get-Date -Format "yyyy-MM-ddTHH:mm:ssK")
  deploy_base_dir = "/export/ops/k8s"
  package_count = $entries.Count
  packages = $entries
}

$json = $manifest | ConvertTo-Json -Depth 5
[System.IO.File]::WriteAllText($ManifestPath, $json, [System.Text.UTF8Encoding]::new($false))
Write-Host "Generated $ManifestPath with $($entries.Count) packages"
python (Join-Path $Root "tools/enrich_manifest.py")
