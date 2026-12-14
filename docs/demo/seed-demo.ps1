# Jeu de données FICTIF pour la démonstration (compte vendeur, clients, produits, commandes).
# Usage (application démarrée) :  powershell -ExecutionPolicy Bypass -File docs/demo/seed-demo.ps1
# Compte de démonstration local uniquement : ne jamais utiliser ces identifiants ailleurs.
param([string]$Api = "http://localhost:5000")
$ErrorActionPreference = "Stop"
$email = "demo.vendeur@example.com"
$pwd_  = "Demo-Local-2026!"

function Call($method, $path, $body, $token) {
    $headers = @{}
    if ($token) { $headers.Authorization = "Bearer $token" }
    $params = @{ Method = $method; Uri = "$Api$path"; Headers = $headers; TimeoutSec = 60 }
    if ($body) {
        $params.ContentType = "application/json; charset=utf-8"
        $params.Body = [Text.Encoding]::UTF8.GetBytes(($body | ConvertTo-Json -Depth 6))
    }
    Invoke-RestMethod @params
}

# Compte vendeur (connexion, ou inscription au premier lancement)
try   { $auth = Call POST "/api/auth/signin" @{ email = $email; password = $pwd_ } }
catch { $auth = Call POST "/api/auth/signup" @{ firstName = "Demo"; lastName = "Vendeur"; email = $email; password = $pwd_ } }
$t = $auth.accessToken

if ((Call GET "/api/products?pageSize=1" $null $t).total -gt 0) { Write-Output "Données déjà présentes."; return }

$clients = @(
    @("Amira", "Ben Salah", "amira.bensalah@example.com", "Tunis"),
    @("Youssef", "Trabelsi", "youssef.trabelsi@example.com", "Sfax"),
    @("Lina", "Gharbi", "lina.gharbi@example.com", "Sousse"),
    @("Karim", "Jlassi", "karim.jlassi@example.com", "Bizerte"),
    @("Sarra", "Mejri", "sarra.mejri@example.com", "Nabeul")
) | ForEach-Object {
    Call POST "/api/customers" @{ firstName = $_[0]; lastName = $_[1]; email = $_[2]; phone = $null
        address = @{ street = "1 avenue de la Liberté"; city = $_[3]; postalCode = "1000"; country = "Tunisie" } } $t
}

$produits = @(
    @("Clavier mécanique", "Informatique", 189.0, 40), @("Souris sans fil", "Informatique", 59.9, 75),
    @("Écran 27 pouces", "Informatique", 649.0, 12),   @("Casque audio", "Audio", 149.5, 30),
    @("Webcam HD", "Informatique", 99.0, 4),           @("Enceinte Bluetooth", "Audio", 119.0, 22)
) | ForEach-Object {
    Call POST "/api/products" @{ name = $_[0]; category = $_[1]; price = $_[2]; stock = $_[3]; description = $null; imageUrl = $null } $t
}

# Commandes : (client, lignes, statuts à appliquer)
$commandes = @(
    @(0, @(@(0, 2), @(1, 2)), @("CONFIRMED", "SHIPPED", "DELIVERED")),
    @(1, @(,@(2, 1)),         @("CONFIRMED", "SHIPPED")),
    @(2, @(@(3, 2), @(5, 1)), @("CONFIRMED")),
    @(3, @(,@(4, 1)),         @()),
    @(4, @(,@(1, 3)),         @("CANCELLED")),
    @(0, @(,@(5, 2)),         @("CONFIRMED", "SHIPPED", "DELIVERED"))
)
foreach ($c in $commandes) {
    $items = @($c[1] | ForEach-Object { $p = $produits[$_[0]]
        @{ productId = $p.id; productName = $p.name; quantity = $_[1]; unitPrice = $p.price } })
    $o = Call POST "/api/orders" @{ customerId = $clients[$c[0]].id; items = $items } $t
    foreach ($s in $c[2]) { $null = Call PATCH "/api/orders/$($o.id)/status" @{ status = $s } $t }
}
Write-Output "Données de démonstration créées : 5 clients, 6 produits, 6 commandes."
