<?php
// Crea la cuenta técnica de KERASS con el rol mínimo, "user", usando la propia API de la copia.
declare(strict_types=1);

function call(string $method, string $path, array $body, array $headers = []): array
{
    $context = stream_context_create(['http' => ['method' => $method, 'ignore_errors' => true,
        'header' => ['Content-Type: application/json', 'Accept: application/json', ...$headers], 'content' => json_encode($body, JSON_THROW_ON_ERROR)]]);
    $answer = file_get_contents('http://nginx/api/v1' . $path, false, $context);

    return [(int) explode(' ', $http_response_header[0])[1], json_decode((string) $answer, true), $http_response_header];
}

[$status, $login, $headers] = call('POST', '/auth/login', ['email' => 'admin@leviair-copia.example', 'password' => getenv('ADMIN_PASSWORD')]);
if ($status !== 200) { exit("No se pudo iniciar sesión: $status\n"); }
$cookie = '';
foreach ($headers as $header) { if (stripos($header, 'Set-Cookie:') === 0) { $cookie = explode(';', trim(substr($header, 11)))[0]; } }
[$status] = call('POST', '/users', ['name' => 'KERASS ficticio', 'email' => 'kerass@leviair-copia.example', 'password' => getenv('KERASS_PASSWORD'), 'role' => 'user'],
    ["Cookie: $cookie", 'X-CSRF-Token: ' . $login['data']['csrfToken']]);
echo "Cuenta de KERASS: $status\n";
exit($status === 201 ? 0 : 1);
