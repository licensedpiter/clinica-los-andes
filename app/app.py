"""API de citas de la Clínica Los Andes (aplicación base del Proyecto Final, AAS8501).

Agenda citas médicas en una base de datos PostgreSQL.
Escribe un log estructurado (una línea JSON por evento) en la salida estándar.
Incluye rutas de fallas controladas para pruebas de resiliencia y monitoreo.

Configuración por variables de entorno (ver README.md).
"""
import hashlib
import json
import os
import random
import threading
import time
from datetime import datetime, timedelta, timezone

from flask import Flask, jsonify, request
from psycopg_pool import ConnectionPool

app = Flask(__name__)
app.json.ensure_ascii = False

POD = os.environ.get("HOSTNAME", "local")
VERSION = os.environ.get("APP_VERSION", "1.0.0")
MASCARAR = os.environ.get("MASCARAR_DATOS", "false").lower() == "true"
ERROR_RATE = float(os.environ.get("ERROR_RATE", "0"))
LATENCIA_EXTRA_MS = int(os.environ.get("LATENCIA_EXTRA_MS", "0"))
CALCULO_MS = int(os.environ.get("CALCULO_MS", "20"))      # CPU por consulta de la agenda
ARRANQUE_SEG = 5

INICIO = time.time()
estado = {"salud_ok": True, "tabla_lista": False}
reserva = []
_pool = None
_candado = threading.Lock()


def log(nivel, evento, **campos):
    registro = {"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "nivel": nivel,
                "level": {"WARN": "WARNING"}.get(nivel, nivel),
                "evento": evento, "pod": POD, "version": VERSION}
    registro.update(campos)
    print(json.dumps(registro, ensure_ascii=False), flush=True)


def proteger(texto):
    """Devuelve el dato tal cual o enmascarado, según MASCARAR_DATOS."""
    if not MASCARAR or not texto:
        return texto
    return texto[:1] + "*" * max(len(texto) - 3, 0) + texto[-2:]


def contrasena():
    archivo = os.environ.get("DB_PASSWORD_FILE", "/mnt/secretos/db-password")
    if os.path.isfile(archivo):
        with open(archivo, encoding="utf-8") as f:
            return f.read().strip()
    return os.environ.get("DB_PASSWORD", "")


def pool():
    global _pool
    with _candado:
        if _pool is None:
            conninfo = (f"host={os.environ.get('DB_HOST', 'localhost')} port={os.environ.get('DB_PORT', '5432')} "
                        f"dbname={os.environ.get('DB_NAME', 'citas')} user={os.environ.get('DB_USER', 'clinica')} "
                        f"sslmode={os.environ.get('DB_SSLMODE', 'require')} connect_timeout=3")
            _pool = ConnectionPool(conninfo, kwargs={"password": contrasena()}, min_size=1, max_size=4, check=ConnectionPool.check_connection,
                                   open=False, timeout=5)
            _pool.open(wait=False)
    return _pool


def asegurar_tabla():
    if estado["tabla_lista"]:
        return
    with pool().connection() as c:
        c.execute("""CREATE TABLE IF NOT EXISTS citas (
            id SERIAL PRIMARY KEY, paciente TEXT NOT NULL, ci TEXT NOT NULL, medico TEXT NOT NULL,
            sede TEXT NOT NULL, fecha_hora TIMESTAMPTZ NOT NULL, creada TIMESTAMPTZ NOT NULL DEFAULT now())""")
    estado["tabla_lista"] = True


def simular():
    """Latencia y errores simulados (ERROR_RATE, LATENCIA_EXTRA_MS)."""
    if LATENCIA_EXTRA_MS:
        time.sleep(LATENCIA_EXTRA_MS / 1000)
    return random.random() < ERROR_RATE


def trabajo_cpu():
    """Consume CPU a propósito (CALCULO_MS por consulta), como lo haría el procesamiento real
    de la aplicación. Sirve para que el autoescalado reaccione a la carga."""
    fin = time.time() + CALCULO_MS / 1000
    x = "0"
    while time.time() < fin:
        x = hashlib.sha256(x.encode()).hexdigest()


def fila(r):
    return {"id": r[0], "paciente": r[1], "ci": r[2], "medico": r[3], "sede": r[4],
            "fecha_hora": r[5].isoformat(), "creada": r[6].isoformat()}


def insertar(c, p):
    return c.execute("INSERT INTO citas (paciente, ci, medico, sede, fecha_hora) VALUES (%s,%s,%s,%s,%s) RETURNING id",
                     (p["paciente"], p["ci"], p["medico"], p["sede"], p["fecha_hora"])).fetchone()[0]


@app.get("/")
def inicio():
    return jsonify(servicio="API de citas · Clínica Los Andes", pod=POD, version=VERSION)


@app.get("/citas")
def listar():
    t0 = time.time()
    fecha = request.args.get("fecha")
    try:
        if simular():
            raise RuntimeError("error simulado")
        trabajo_cpu()
        asegurar_tabla()
        with pool().connection() as c:
            if fecha:
                filas = c.execute("SELECT * FROM citas WHERE fecha_hora::date = %s ORDER BY fecha_hora LIMIT 100", (fecha,)).fetchall()
            else:
                filas = c.execute("SELECT * FROM citas ORDER BY id DESC LIMIT 20").fetchall()
    except Exception as e:  # noqa: BLE001
        log("ERROR", "error_consulta_citas", detalle=str(e)[:200], ms=round((time.time() - t0) * 1000))
        return jsonify(error="servicio no disponible", pod=POD), 503
    log("INFO", "consulta_citas", cantidad=len(filas), ms=round((time.time() - t0) * 1000))
    return jsonify(citas=[fila(r) for r in filas], pod=POD)


@app.post("/citas")
def crear():
    t0 = time.time()
    p = request.get_json(silent=True) or {}
    faltan = [k for k in ("paciente", "ci", "medico", "sede", "fecha_hora") if not p.get(k)]
    if faltan:
        log("WARN", "cita_invalida", faltan=faltan)
        return jsonify(error="faltan datos", campos=faltan), 400
    try:
        if simular():
            raise RuntimeError("error simulado")
        asegurar_tabla()
        with pool().connection() as c:
            nuevo = insertar(c, p)
    except Exception as e:  # noqa: BLE001
        log("ERROR", "error_crear_cita", detalle=str(e)[:200], ms=round((time.time() - t0) * 1000))
        return jsonify(error="servicio no disponible", pod=POD), 503
    log("INFO", "cita_creada", id=nuevo, paciente=proteger(p["paciente"]), ci=proteger(str(p["ci"])),
        medico=p["medico"], sede=p["sede"], ms=round((time.time() - t0) * 1000))
    return jsonify(id=nuevo, pod=POD), 201


NOMBRES = ["Ana Rojas", "Luis Vaca", "María Suárez", "Jorge Áñez", "Carla Justiniano", "Pedro Montaño", "Rosa Saucedo", "Diego Peña"]
MEDICOS = ["Dra. Méndez", "Dr. Arteaga", "Dra. Cuéllar", "Dr. Paz"]
SEDES = ["Equipetrol", "Norte", "Plan 3000"]


@app.post("/citas/demo")
def demo():
    """Crea N citas de prueba con datos ficticios (para generar datos y probar la restauración)."""
    n = min(int(request.args.get("n", "10")), 500)
    t0 = time.time()
    try:
        asegurar_tabla()
        ids = []
        with pool().connection() as c:
            for _ in range(n):
                p = {"paciente": random.choice(NOMBRES), "ci": str(random.randint(1_000_000, 9_999_999)),
                     "medico": random.choice(MEDICOS), "sede": random.choice(SEDES),
                     "fecha_hora": (datetime.now(timezone.utc) + timedelta(days=random.randint(0, 14), hours=random.randint(0, 9))).isoformat()}
                ids.append(insertar(c, p))
                log("INFO", "cita_creada", id=ids[-1], paciente=proteger(p["paciente"]), ci=proteger(p["ci"]),
                    medico=p["medico"], sede=p["sede"], ms=0)
    except Exception as e:  # noqa: BLE001
        log("ERROR", "error_crear_cita", detalle=str(e)[:200], ms=round((time.time() - t0) * 1000))
        return jsonify(error="servicio no disponible", pod=POD), 503
    return jsonify(creadas=len(ids), pod=POD), 201


@app.get("/citas/resumen")
def resumen():
    """Cantidad de citas y hora de la última: sirve para medir cuántos datos se perdieron tras una restauración."""
    try:
        asegurar_tabla()
        with pool().connection() as c:
            total, ultima = c.execute("SELECT count(*), max(creada) FROM citas").fetchone()
    except Exception as e:  # noqa: BLE001
        log("ERROR", "error_consulta_citas", detalle=str(e)[:200])
        return jsonify(error="servicio no disponible", pod=POD), 503
    return jsonify(total=total, ultima_creada=ultima.isoformat() if ultima else None, pod=POD)


@app.get("/health")
def health():
    """Sonda de vida: ¿el proceso sigue funcionando?"""
    if not estado["salud_ok"]:
        return jsonify(estado="sin salud", pod=POD), 500
    return jsonify(estado="ok", pod=POD)


@app.get("/ready")
def ready():
    """Sonda de disponibilidad: ¿puede atender ahora? Requiere llegar a la base de datos."""
    if time.time() - INICIO < ARRANQUE_SEG:
        return jsonify(estado="arrancando", pod=POD), 503
    try:
        with pool().connection(timeout=2) as c:
            c.execute("SELECT 1")
    except Exception as e:  # noqa: BLE001
        log("WARN", "bd_no_disponible", detalle=str(e)[:200])
        return jsonify(estado="sin base de datos", pod=POD), 503
    return jsonify(estado="lista", pod=POD)


# ---------- Fallas controladas (solo para pruebas) ----------

@app.post("/romper")
def romper():
    estado["salud_ok"] = False
    log("WARN", "salud_rota_manual")
    return jsonify(pod=POD, accion="la sonda de vida fallará desde ahora")


@app.post("/apagar")
def apagar():
    log("ERROR", "apagado_forzado")
    threading.Timer(0.5, lambda: os._exit(3)).start()
    return jsonify(pod=POD, accion="el proceso terminará en 0,5 s")


@app.post("/memoria")
def memoria():
    mb = int(request.args.get("mb", "100"))
    log("WARN", "reserva_memoria", mb=mb)
    reserva.append(b"x" * (mb * 1024 * 1024))
    return jsonify(pod=POD, reservado_mb=sum(len(r) for r in reserva) // (1024 * 1024))


log("INFO", "inicio_aplicacion", mascarar_datos=MASCARAR, error_rate=ERROR_RATE)
