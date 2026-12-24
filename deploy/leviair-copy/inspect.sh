#!/bin/bash
# Mira directamente las dos bases, la de la copia y la de KERASS de pruebas, y compara sus tickets.
. "$(dirname "$0")/common.sh"
{ echo 'SET SESSION group_concat_max_len = 1000000;'
  echo "SELECT JSON_OBJECT('id', t.id, 'title', t.title, 'description', t.description, 'status', t.status, 'type', t.type, 'priority', p.code, 'category', c.name, 'creator', u.email,
    'touched', t.updated_at <> t.created_at OR t.resolved_at IS NOT NULL OR t.closed_at IS NOT NULL) FROM tickets t JOIN priorities p ON p.id = t.priority_id JOIN ticket_categories c ON c.id = t.category_id JOIN users u ON u.id = t.created_by ORDER BY t.id;"
} | docker exec -i $project-mysql-1 sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot --default-character-set=utf8mb4 -N -B -r leviair' > "$copy/leviair.jsonl"
echo "SELECT json_build_object('reference', reference, 'title', title, 'description', description, 'state', state, 'external', external_id, 'duplicated', duplicated, 'walkthrough', organization_id = 'aaaaaaaa-0000-4000-8000-000000000001') FROM tickets" | postgres_ > "$copy/kerass.jsonl"
printf 'comentarios %s\nadjuntos %s\nhistorial distinto del alta %s\n' $(echo "SELECT (SELECT count(*) FROM ticket_comments), (SELECT count(*) FROM ticket_attachments), (SELECT count(*) FROM ticket_history WHERE field <> 'created')" | mysql_) | tee "$copy/untouched"
echo "acciones de KERASS en la auditoría de LEVIAIR:"
echo "SELECT concat('  ', a.action, ' ', count(*)) FROM audit_logs a JOIN users u ON u.id = a.user_id WHERE u.email = 'kerass@leviair-copia.example' GROUP BY a.action" | mysql_
COPY="$copy" node -e '
const fs = require("fs"), read = name => fs.readFileSync(`${process.env.COPY}/${name}.jsonl`, "utf8").split("\n").filter(Boolean).map(line => JSON.parse(line));
const leviair = read("leviair"), kerass = new Map(read("kerass").map(ticket => [ticket.reference, ticket])), problems = [], seen = new Map();
let matched = 0;
for (const ticket of leviair) {
  const reference = /^\[(KERASS-[0-9A-Z]{12})\]/.exec(ticket.title)?.[1];
  if (!reference) { problems.push(`ticket ${ticket.id} sin referencia`); continue; }
  if (seen.has(reference)) problems.push(`duplicado: tickets ${seen.get(reference)} y ${ticket.id}`);
  seen.set(reference, ticket.id);
  if (ticket.status !== "new" || ticket.touched) problems.push(`ticket ${ticket.id} modificado`);
  if (ticket.creator !== "kerass@leviair-copia.example" || ticket.type !== "incident") problems.push(`ticket ${ticket.id}: autor o tipo`);
  const own = kerass.get(reference);
  if (!own) continue;
  matched++;
  if (own.state !== "sent" || own.duplicated || own.external !== String(ticket.id) || own.title !== ticket.title || own.description !== ticket.description) problems.push(`ticket ${ticket.id}: no coincide con KERASS`);
  // Ni identificadores, ni direcciones, ni correos, ni el nombre de este equipo o su usuario.
  const text = `${ticket.title}\n${ticket.description}`, names = [process.env.COMPUTERNAME, process.env.USERNAME].filter(name => name?.length > 1);
  if (/[0-9a-f]{8}-[0-9a-f]{4}-|\d+\.\d+\.\d+\.\d+|([0-9a-f]{2}[:-]){5}|@|\\/i.test(text) || names.some(name => new RegExp(`(^|[^a-z0-9ñáéíóú])${name.replace(/[^a-z0-9]/gi, "\\$&")}([^a-z0-9ñáéíóú]|$)`, "i").test(text))) problems.push(`ticket ${ticket.id}: dato no permitido`);
}
const walk = [...kerass.values()].filter(ticket => ticket.walkthrough);
if (!walk.length) problems.push("no hay tickets del recorrido que comparar: ejecuta antes walkthrough.sh");
for (const ticket of walk) if (!seen.has(ticket.reference)) problems.push("falta en LEVIAIR un ticket del recorrido");
const count = key => Object.entries(Object.groupBy(leviair, ticket => ticket[key])).map(([name, list]) => `${name} ${list.length}`).join(", ");
console.log(`tickets en LEVIAIR: ${leviair.length}; referencias distintas: ${seen.size}; comprobados con KERASS: ${matched}; del recorrido: ${walk.length}`);
console.log(`estado: ${count("status")}; prioridad: ${count("priority")}; categoría: ${count("category")}`);
const example = leviair.find(ticket => ticket.title.includes("Puesto ficticio 1"));
if (example) console.log(`\nEjemplo, ticket ${example.id}:\n${example.title}\n---\n${example.description}\n`);
if (!/comentarios 0\nadjuntos 0\nhistorial distinto del alta 0/.test(fs.readFileSync(`${process.env.COPY}/untouched`, "utf8"))) problems.push("hay comentarios, adjuntos o cambios");
if (problems.length) { console.error("INCORRECTO\n" + problems.join("\n")); process.exit(1); }
console.log("Bases coherentes: sin duplicados, sin cambios y sin datos no permitidos.");'
