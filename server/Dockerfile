# Cada imagen se fija por su huella (sha256): la etiqueta sola podría apuntar mañana a otro contenido.

# Etapa 1: compilar.
FROM mcr.microsoft.com/dotnet/sdk:10.0.405@sha256:5545bf4f5f5188257bfb050ddc66001bb2307f92d198d637108ffd9e397ec644 AS sdk

FROM sdk AS build
ENV DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
WORKDIR /src
# Primero solo los archivos de proyecto: si no cambian, Docker reutiliza los paquetes ya descargados.
COPY global.json Directory.Build.props Kerass.Server.slnx ./
COPY src/Kerass.Admin/Kerass.Admin.csproj src/Kerass.Admin/
COPY src/Kerass.Api/Kerass.Api.csproj src/Kerass.Api/
COPY src/Kerass.Core/Kerass.Core.csproj src/Kerass.Core/
COPY src/Kerass.Itsm/Kerass.Itsm.csproj src/Kerass.Itsm/
COPY src/Kerass.Storage/Kerass.Storage.csproj src/Kerass.Storage/
COPY tests/Kerass.IntegrationTests/Kerass.IntegrationTests.csproj tests/Kerass.IntegrationTests/
COPY tests/Kerass.LeviairSimulator/Kerass.LeviairSimulator.csproj tests/Kerass.LeviairSimulator/
COPY tests/Kerass.UnitTests/Kerass.UnitTests.csproj tests/Kerass.UnitTests/
RUN dotnet restore Kerass.Server.slnx
COPY . .
# Kerass.Core lleva el esquema dentro. "contracts" es un contexto adicional, definido en compose.yaml.
COPY --from=contracts report.schema.json /contracts/
RUN dotnet build Kerass.Server.slnx -c Release --no-restore

# Etapa 2: pruebas. Se ejecutan los dos programas de xUnit; si falla alguno, el código de salida es 1.
FROM build AS test
ENV TESTINGPLATFORM_TELEMETRY_OPTOUT=1
USER $APP_UID
ENTRYPOINT ["sh", "-c", "code=0; for name in UnitTests IntegrationTests; do dotnet tests/Kerass.$name/bin/Release/net10.0/Kerass.$name.dll || code=1; done; exit $code"]

# Etapa 3: preparar solo los archivos que necesita cada programa.
FROM build AS publish
RUN dotnet publish src/Kerass.Api/Kerass.Api.csproj -c Release --no-build -o /app \
 && dotnet publish src/Kerass.Admin/Kerass.Admin.csproj -c Release --no-build -o /admin

# Aparte: crea el certificado de desarrollo. Al estrenar el volumen, Docker copia el dueño y los permisos de esta carpeta.
FROM sdk AS certificate
COPY create-certificate.sh /
RUN install -d -o $APP_UID -g $APP_UID -m 700 /certificates
USER $APP_UID
ENTRYPOINT ["sh", "/create-certificate.sh"]

# Etapa 4: imágenes finales, sin compilador, código fuente ni pruebas. Comparten la base, que solo se descarga una vez.
FROM mcr.microsoft.com/dotnet/aspnet:10.0.16@sha256:e83845da0084bbd5e7ec2caf16a003804bfe8758096e83bb6490e3b4081f432b AS runtime
WORKDIR /app

FROM runtime AS admin
COPY --from=publish /admin .
USER $APP_UID
ENTRYPOINT ["dotnet", "Kerass.Admin.dll"]

FROM runtime AS final
COPY --from=publish /app .
USER $APP_UID
ENTRYPOINT ["dotnet", "Kerass.Api.dll"]
