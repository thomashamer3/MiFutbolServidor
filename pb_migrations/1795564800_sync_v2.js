/// <reference path="../pb_data/types.d.ts" />
// Contrato de sync v2 (ver CONTRATO_SYNC.md): las 4 colecciones comparten esquema.
const COLECCIONES = ["canchas_sync", "camisetas_sync", "botines_sync", "partidos_sync"];

const DUENO = "owner = @request.auth.id";

function coleccionSync(nombre) {
  return new Collection({
    type: "base",
    name: nombre,
    listRule: DUENO,
    viewRule: DUENO,
    createRule: "@request.auth.id != '' && " + DUENO,
    // El owner no se puede cambiar: o no viene en el cuerpo o sigue siendo el usuario.
    updateRule: DUENO + " && (@request.body.owner:isset = false || @request.body.owner = @request.auth.id)",
    deleteRule: DUENO,
    fields: [
      { name: "uuid", type: "text", required: true, max: 100 },
      { name: "owner", type: "text", required: true, max: 100 },
      { name: "deleted", type: "bool" },
      {
        name: "updated_at_client",
        type: "text",
        required: true,
        max: 30,
        // UTC ISO con milisegundos y Z: 2026-11-25T18:04:05.123Z
        pattern: "^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}\\.\\d{3}Z$",
      },
      { name: "schema_version", type: "number", required: true, onlyInt: true, min: 2 },
      { name: "payload", type: "json", maxSize: 2097152 },
      { name: "created", type: "autodate", onCreate: true, onUpdate: false },
      { name: "updated", type: "autodate", onCreate: true, onUpdate: true },
    ],
    indexes: [
      "CREATE UNIQUE INDEX idx_" + nombre + "_owner_uuid ON " + nombre + " (owner, uuid)",
      "CREATE INDEX idx_" + nombre + "_updated_id ON " + nombre + " (updated, id)",
    ],
  });
}

migrate((app) => {
  for (const nombre of COLECCIONES) {
    app.save(coleccionSync(nombre));
  }
}, (app) => {
  for (const nombre of COLECCIONES) {
    app.delete(app.findCollectionByNameOrId(nombre));
  }
});
