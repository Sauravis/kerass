# Cada imagen se fija por su huella (sha256): la etiqueta sola podría apuntar mañana a otro contenido.

# Etapa 1: compilar.
FROM mcr.microsoft.com/dotnet/sdk:10.0.405@sha256:5545bf4f5f5188257bfb050ddc66001bb2307f92d198d637108ffd9e397ec644 AS build
ENV DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
WORKDIR /src
# Primero solo los archivos de proyecto: si no cambian, Docker reutiliza los paquetes ya descargados.
COPY global.json Directory.Build.props Kerass.Server.slnx ./
COPY src/Kerass.Api/Kerass.Api.csproj src/Kerass.Api/
COPY tests/Kerass.IntegrationTests/Kerass.IntegrationTests.csproj tests/Kerass.IntegrationTests/
RUN dotnet restore Kerass.Server.slnx
COPY . .
RUN dotnet build Kerass.Server.slnx -c Release --no-restore

# Etapa 2: pruebas. Se ejecuta directamente el programa de pruebas de xUnit.
FROM build AS test
ENV TESTINGPLATFORM_TELEMETRY_OPTOUT=1
USER $APP_UID
ENTRYPOINT ["dotnet", "tests/Kerass.IntegrationTests/bin/Release/net10.0/Kerass.IntegrationTests.dll"]

# Etapa 3: preparar solo los archivos que necesita la API.
FROM build AS publish
RUN dotnet publish src/Kerass.Api/Kerass.Api.csproj -c Release --no-build -o /app

# Etapa 4: imagen final, sin compilador, código fuente ni pruebas.
FROM mcr.microsoft.com/dotnet/aspnet:10.0.16@sha256:e83845da0084bbd5e7ec2caf16a003804bfe8758096e83bb6490e3b4081f432b AS final
WORKDIR /app
COPY --from=publish /app .
USER $APP_UID
ENTRYPOINT ["dotnet", "Kerass.Api.dll"]
