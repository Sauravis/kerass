# Imágenes de la prueba con la copia de LEVIAIR. Parte de la imagen de pruebas normal, que ya trae el SDK y los paquetes,
# y compila sin red: si faltara alguno, falla en vez de descargarlo.
ARG BASE=kerass-tests:dev
FROM ${BASE} AS build
USER root
RUN rm -rf /src/* /contracts
WORKDIR /src
COPY . .
COPY --from=contracts report.schema.json /contracts/
RUN --network=none dotnet build Kerass.Server.slnx -c Release -p:NuGetAudit=false \
 && dotnet build tests/Kerass.LeviairProxy/Kerass.LeviairProxy.csproj -c Release -p:NuGetAudit=false \
 && dotnet build tests/Kerass.LeviairTests/Kerass.LeviairTests.csproj -c Release -p:NuGetAudit=false \
 && dotnet publish src/Kerass.Api/Kerass.Api.csproj -c Release --no-build -o /app \
 && dotnet publish src/Kerass.Admin/Kerass.Admin.csproj -c Release --no-build -o /admin \
 && dotnet publish tests/Kerass.LeviairProxy/Kerass.LeviairProxy.csproj -c Release --no-build -o /proxy

FROM build AS tests
USER $APP_UID
ENTRYPOINT ["dotnet", "tests/Kerass.LeviairTests/bin/Release/net10.0/Kerass.LeviairTests.dll"]

FROM mcr.microsoft.com/dotnet/aspnet:10.0.16@sha256:e83845da0084bbd5e7ec2caf16a003804bfe8758096e83bb6490e3b4081f432b AS runtime
WORKDIR /app

FROM runtime AS proxy
COPY --from=build /proxy .
USER $APP_UID
ENTRYPOINT ["dotnet", "Kerass.LeviairProxy.dll"]

FROM runtime AS admin
COPY --from=build /admin .
USER $APP_UID
ENTRYPOINT ["dotnet", "Kerass.Admin.dll"]

FROM runtime AS api
COPY --from=build /app .
USER $APP_UID
ENTRYPOINT ["dotnet", "Kerass.Api.dll"]
