#!/bin/bash
# Comprueba con lo que dice Docker que la copia está aislada. Solo lee.
. "$(dirname "$0")/common.sh"
docker inspect $(docker ps -aq --filter label=com.docker.compose.project=$project) > "$copy/containers.json"
docker network inspect ${project}_leviair ${project}_kerass > "$copy/networks.json"
COPY="$copy" REPO="$(pwd -W)" node -e '
const fs = require("fs"), { COPY, REPO } = process.env, read = name => JSON.parse(fs.readFileSync(`${COPY}/${name}.json`));
const clean = text => text.replaceAll("\\", "/").toLowerCase().replace(/^\/(run\/desktop\/mnt\/host|host_mnt)\/([a-z])\//, "$2:/");
const problems = [], bad = (name, what) => problems.push(`${name}: ${what}`), P = "kerass-leviair-copia";
// Los servicios, aunque estén parados, y cualquier otro contenedor en marcha. Uno suelto y ya terminado no puede hacer nada.
const active = read("containers").filter(item => item.State.Running || item.Config.Labels["com.docker.compose.oneoff"] === "False");
for (const item of active) {
  const name = item.Name.slice(1), service = item.Config.Labels["com.docker.compose.service"], networks = Object.keys(item.NetworkSettings.Networks);
  if (Object.keys(item.HostConfig.PortBindings ?? {}).length || item.HostConfig.PublishAllPorts) bad(name, "publica puertos");
  const expected = service === "proxy" ? [`${P}_kerass`, `${P}_leviair`] : [["mysql", "php", "nginx"].includes(service) ? `${P}_leviair` : `${P}_kerass`];
  if (networks.sort().join() !== expected.join()) bad(name, "redes " + networks);
  for (const mount of item.Mounts) {
    if (mount.Type === "volume" ? ![`${P}_mysql`, `${P}_php_sessions`].includes(mount.Name)
      : ![COPY, REPO + "/deploy", REPO + "/contracts"].some(root => clean(mount.Source).startsWith(root.toLowerCase() + "/") || clean(mount.Source) === root.toLowerCase()) || mount.RW) bad(name, "montaje " + mount.Destination);
  }
  if (item.HostConfig.Privileged || item.HostConfig.ExtraHosts?.length) bad(name, "privilegios o destinos añadidos");
}
for (const network of read("networks")) {
  if (!network.Internal) bad(network.Name, "tiene salida");
  for (const guest of Object.values(network.Containers)) if (!guest.Name.startsWith(P)) bad(network.Name, "la usa " + guest.Name);
}
if (problems.length) { console.error("AISLAMIENTO INCORRECTO\n" + problems.join("\n")); process.exit(1); }
console.log("Aislamiento correcto:", active.length, "contenedores, sin puertos, redes internas y volúmenes propios.");'
