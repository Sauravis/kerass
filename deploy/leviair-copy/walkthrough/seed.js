// Organización y equipos ficticios del recorrido: el SQL sale por la salida estándar; los códigos y un informe, a la carpeta indicada.
const crypto = require("crypto"), fs = require("fs"), folder = process.argv[2];
const organization = "aaaaaaaa-0000-4000-8000-000000000001", codes = [];
let sql = `SELECT set_config('kerass.organization_id','${organization}',true);INSERT INTO organizations(id,name) VALUES('${organization}','Recorrido ficticio');\n`;
for (let i = 1; i <= 4; i++) {
  const device = `bbbbbbbb-0000-4000-8000-00000000000${i}`, code = "kerass_enroll_" + crypto.randomBytes(32).toString("base64url");
  codes.push(code);
  sql += `INSERT INTO devices(id,organization_id,alias) VALUES('${device}','${organization}','Puesto ficticio ${i}');INSERT INTO enrollment_codes(organization_id,device_id,code_hash) VALUES('${organization}','${device}',decode('${crypto.createHash("sha256").update(code).digest("hex")}','hex'));\n`;
}
fs.writeFileSync(`${folder}/codes`, codes.join("\n") + "\n");
// El ejemplo con problemas, pero solo con sus advertencias.
const report = JSON.parse(fs.readFileSync("contracts/examples/report-problems.json"));
report.findings = report.findings.filter(finding => finding.severity === "warning");
report.overall_status = "warning";
fs.writeFileSync(`${folder}/report-warnings.json`, JSON.stringify(report));
process.stdout.write(sql);
