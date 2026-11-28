#!/usr/bin/env python3
"""Contrato de caja contra dos procesos reales y PostgreSQL descartable.

Reutiliza solamente el empaquetado y las opciones de application_test; no hereda sus
casos CRUD antiguos. Los datos históricos se preparan por SQL privado del fixture.
"""
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
from http.client import HTTPConnection, HTTPException
import json
import os
from pathlib import Path
import select
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
sys.dont_write_bytecode = True
import application_test as packaging

CONFIG = packaging.CONFIG
ENTITIES = sorted(packaging.ENTITIES)


def instant(value):
    return value.astimezone(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


class CashierTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not CONFIG.with_libpq or not CONFIG.liquibase:
            raise RuntimeError("Ejecutar con --with-libpq, opciones de libpq y --liquibase; requiere Docker")
        # El helper usa addClassCleanup y atributos de cls: conserva la propiedad del fixture.
        packaging.ApplicationTest.setUpClass.__func__(cls)
        directory = tempfile.TemporaryDirectory(prefix="supermercado cashier test ")
        cls.addClassCleanup(directory.cleanup)
        cls.workspace = Path(directory.name).resolve()
        cls.framework = cls.workspace / "framework"
        shutil.copytree(cls.template, cls.framework)
        cls.application = cls.framework / "examples/supermercado"
        cls.prefix = cls.workspace / "installed"
        flags = [f"-D{name}={getattr(CONFIG, name.replace('-', '_'))}" for name in
                 ("libpq-prefix", "libpq-include", "libpq-lib") if getattr(CONFIG, name.replace('-', '_'))]
        build = subprocess.run([CONFIG.zig, "build", "--prefix", str(cls.prefix), *flags],
                               cwd=cls.application, capture_output=True, text=True, timeout=240)
        if build.returncode:
            raise RuntimeError(build.stdout + build.stderr)
        cls.container = "supermercado-cashier-" + cls.workspace.name.rsplit(" ", 1)[-1]
        cls.addClassCleanup(subprocess.run, ["docker", "rm", "--force", cls.container], capture_output=True, timeout=30)
        subprocess.run(["docker", "run", "--detach", "--rm", "--name", cls.container, "--publish", "127.0.0.1::5432",
                        "--env", "POSTGRES_DB=supermercado", "--env", "POSTGRES_PASSWORD=postgres",
                        "postgres:18.4-alpine3.24"], check=True, capture_output=True, timeout=90)
        deadline = time.monotonic() + 60
        while subprocess.run(["docker", "exec", cls.container, "pg_isready", "-h", "127.0.0.1", "-U", "postgres"],
                             capture_output=True, timeout=10).returncode:
            if time.monotonic() > deadline:
                raise RuntimeError("PostgreSQL no quedó listo")
            time.sleep(.1)
        port = subprocess.check_output(["docker", "port", cls.container, "5432/tcp"], text=True).strip().rsplit(":", 1)[-1]
        cls.environment = {key: value for key, value in os.environ.items() if not key.startswith("LIQUIBASE_")}
        cls.environment.update(DATABASE_URL=f"postgresql://postgres:postgres@127.0.0.1:{port}/supermercado",
                               LIQUIBASE_URL=f"jdbc:postgresql://127.0.0.1:{port}/supermercado",
                               LIQUIBASE_BIN=CONFIG.liquibase, LIQUIBASE_USERNAME="postgres", LIQUIBASE_PASSWORD="postgres",
                               HTTP_ADDRESS="127.0.0.1")
        if CONFIG.jdbc_classpath:
            cls.environment["LIQUIBASE_CLASSPATH"] = CONFIG.jdbc_classpath
        cls.ports = []
        cls.processes = []
        # Arranque secuencial: Liquibase termina antes de iniciar el segundo proceso.
        for index in range(2):
            cls.start_backend(index)

    @classmethod
    def start_backend(cls, index):
        port = packaging.free_port()
        log = (cls.workspace / f"backend-{index}-{time.monotonic_ns()}.log").open("w+")
        cls.addClassCleanup(log.close)
        process = subprocess.Popen([str(cls.prefix / "bin/supermercado-backend")], cwd=cls.application,
                                   env={**cls.environment, "HTTP_PORT": str(port)}, stdout=log, stderr=log,
                                   start_new_session=True)
        cls.addClassCleanup(packaging.stop, process)
        deadline = time.monotonic() + 60
        while True:
            if process.poll() is not None or time.monotonic() > deadline:
                log.seek(0)
                raise RuntimeError(log.read())
            try:
                status, _ = cls.send(port, "GET", "/api/productos")
                if status == 200:
                    break
            except (OSError, HTTPException):
                pass
            time.sleep(.1)
        if index == len(cls.ports):
            cls.ports.append(port)
            cls.processes.append(process)
        else:
            cls.ports[index] = port
            cls.processes[index] = process

    @classmethod
    def sql(cls, statement):
        result = subprocess.run(["docker", "exec", "-i", cls.container, "psql", "-XAtq", "-v", "ON_ERROR_STOP=1",
                                 "-U", "postgres", "-d", "supermercado"], input=statement,
                                capture_output=True, text=True, timeout=15)
        if result.returncode:
            raise RuntimeError(result.stderr)
        return result.stdout.strip()

    @staticmethod
    def send(port, method, path, body=None):
        connection = HTTPConnection("127.0.0.1", port, timeout=15)
        try:
            connection.request(method, path, None if body is None else json.dumps(body), {"Content-Type": "application/json"})
            response = connection.getresponse()
            return response.status, json.loads(response.read())
        finally:
            connection.close()

    def http(self, method, path, body=None, status=200, backend=0, code=None):
        actual, value = self.send(self.ports[backend], method, path, body)
        self.assertEqual(actual, status, value)
        if code:
            self.assertEqual(value["error"]["code"], code)
        return value

    def setUp(self):
        self.sql("TRUNCATE " + ",".join(ENTITIES) + " RESTART IDENTITY CASCADE;" + """
            INSERT INTO productos VALUES (1,'Yerba','Paquete'),(2,'Arroz','Bolsa');
            INSERT INTO clientes VALUES (1,'Ana');
            INSERT INTO productos_precios VALUES (101,1,'2020-01-01T00:00:00Z',199),(201,2,'2020-01-01T00:00:00Z',350);
            INSERT INTO descuentos_cantidad VALUES (301,1,'2020-01-01T00:00:00Z',3,10,true);
        """)

    def open_cart(self, customer=None, backend=0):
        value = self.http("POST", "/api/caja/carritos", {} if customer is None else {"id_cliente": customer}, 201, backend)
        self.assertIsInstance(value["carrito"]["id"], int)
        self.assertGreater(value["carrito"]["id"], 0)
        return value

    def add(self, cart, product=1, quantity=1, **kwargs):
        return self.http("POST", f"/api/caja/carritos/{cart}/items", {"id_producto": product, "cantidad": quantity}, **kwargs)

    def close_cart(self, cart, **kwargs):
        return self.http("POST", f"/api/caja/carritos/{cart}/cerrar", {}, **kwargs)

    def test_sequence_migration_preserves_existing_identifiers(self):
        """La migración de secuencias respeta los IDs de carritos y tickets ya existentes."""
        baseline = (self.application / "db/changes/000001_baseline.sql").read_text()
        upgrade = (self.application / "db/changes/000002_cashier_ids.sql").read_text()
        try:
            output = self.sql("CREATE SCHEMA cashier_upgrade; SET search_path TO cashier_upgrade;\n" + baseline + "\n"
                              "INSERT INTO carritos VALUES (900,'2020-01-01','cerrado',NULL);"
                              "INSERT INTO tickets VALUES (901,900,'2020-01-01',0,NULL);\n" + upgrade + "\n"
                              "SELECT nextval('carritos_id_seq')::text || ',' || nextval('tickets_id_seq')::text || ',' || (SELECT count(*) FROM carritos)::text;")
            self.assertEqual(output.splitlines()[-1], "901,902,1")
        finally:
            self.sql("DROP SCHEMA IF EXISTS cashier_upgrade CASCADE")

    def test_initialization_from_zero_includes_sequence_infrastructure(self):
        """Init-migrations desde cero también genera las secuencias que necesita el servicio."""
        with tempfile.TemporaryDirectory(prefix="supermercado cashier init ") as folder:
            copied = Path(folder)/"framework"
            shutil.copytree(self.framework,copied,ignore=shutil.ignore_patterns(".zig-cache","zig-out"))
            application = copied/"examples/supermercado"
            shutil.rmtree(application/"db")
            result = subprocess.run([CONFIG.zig,"build","init-migrations"],cwd=application,capture_output=True,text=True,timeout=240)
            self.assertEqual(result.returncode,0,result.stdout+result.stderr)
            baseline = (application/"db/changes/000001_baseline.sql").read_text()
            try:
                output = self.sql("CREATE SCHEMA cashier_init; SET search_path TO cashier_init;\n" + baseline + "\n"
                                  "SELECT nextval('carritos_id_seq')::text || ',' || nextval('tickets_id_seq')::text;")
                self.assertEqual(output.splitlines()[-1],"1,1")
            finally:
                self.sql("DROP SCHEMA IF EXISTS cashier_init CASCADE")

    def test_open_empty_cart_and_server_time(self):
        """La apertura asigna ID y fecha del servidor y admite cliente anónimo o registrado."""
        before = datetime.now(timezone.utc) - timedelta(seconds=1)
        anonymous = self.open_cart()
        after = datetime.now(timezone.utc) + timedelta(seconds=1)
        self.assertEqual(anonymous["items"], [])
        self.assertEqual(anonymous["subtotal"], 0)
        self.assertEqual(anonymous["carrito"]["estado"], "abierto")
        self.assertIsNone(anonymous["carrito"]["id_cliente"])
        opened = datetime.fromisoformat(anonymous["carrito"]["fecha_inicio"].replace("Z", "+00:00"))
        self.assertTrue(before <= opened <= after)
        named = self.open_cart(1, backend=1)
        self.assertEqual(named["carrito"]["id_cliente"], 1)
        self.assertNotEqual(named["carrito"]["id"], anonymous["carrito"]["id"])

    def test_add_set_remove_and_discount_groups(self):
        """Agregar acumula unidades y cambiar o quitar recalcula los grupos completos."""
        cart = self.open_cart()["carrito"]["id"]
        self.assertEqual(self.add(cart, quantity=2)["subtotal"], 398)
        three = self.add(cart)
        self.assertEqual(three["subtotal"], 537)
        self.assertEqual(len(three["items"]), 1)
        item = three["items"][0]
        self.assertEqual((item["cantidad"], item["precio_unitario"], item["bruto"], item["descuento"], item["total"]), (3,199,597,60,537))
        two = self.http("PUT", f"/api/caja/carritos/{cart}/items/1", {"cantidad": 2})
        self.assertEqual(two["subtotal"], 398)
        empty = self.http("DELETE", f"/api/caja/carritos/{cart}/items/1")
        self.assertEqual((empty["items"], empty["subtotal"]), ([], 0))
        self.assertEqual(self.http("GET", f"/api/caja/carritos/{cart}"), empty)

    def test_set_quantity_is_absolute_and_missing_lines_are_rejected(self):
        """PUT fija una cantidad absoluta y no crea renglones ausentes ni acepta cero."""
        cart = self.open_cart()["carrito"]["id"]
        self.http("PUT", f"/api/caja/carritos/{cart}/items/1", {"cantidad":2}, 404, code="item_not_found")
        self.http("DELETE", f"/api/caja/carritos/{cart}/items/1", status=404, code="item_not_found")
        self.add(cart)
        first = self.http("PUT", f"/api/caja/carritos/{cart}/items/1", {"cantidad":3})
        self.assertEqual(self.http("PUT", f"/api/caja/carritos/{cart}/items/1", {"cantidad":3}), first)
        self.http("PUT", f"/api/caja/carritos/{cart}/items/1", {"cantidad":0}, 422, code="quantity_must_be_positive")
        self.assertEqual(self.http("GET", f"/api/caja/carritos/{cart}"), first)

    def test_versions_are_selected_at_opening_even_for_first_late_addition(self):
        """Agregar después de nuevas versiones conserva las condiciones de la apertura."""
        opened = self.open_cart()
        cart = opened["carrito"]["id"]
        later = instant(datetime.fromisoformat(opened["carrito"]["fecha_inicio"].replace("Z", "+00:00")) + timedelta(seconds=1))
        self.sql(f"INSERT INTO productos_precios VALUES (102,1,'{later}',999);"
                 f"INSERT INTO descuentos_cantidad VALUES (302,1,'{later}',1,99,false);")
        value = self.add(cart, quantity=3)
        self.assertEqual(value["subtotal"], 537)
        self.assertEqual((value["items"][0]["id_precio"], value["items"][0]["id_descuento"]), (101,301))
        self.http("DELETE", f"/api/caja/carritos/{cart}/items/1")
        self.assertEqual(self.add(cart, quantity=3)["subtotal"], 537)

    def test_inactive_version_does_not_revive_old_promotion(self):
        """La versión inactiva más reciente anula la promoción anterior."""
        self.sql("INSERT INTO descuentos_cantidad VALUES (302,1,'2021-01-01T00:00:00Z',3,10,false);")
        value = self.add(self.open_cart()["carrito"]["id"], quantity=3)
        self.assertEqual(value["subtotal"], 597)
        self.assertIsNone(value["items"][0]["id_descuento"])

    def test_missing_entities_and_no_price_have_no_partial_writes(self):
        """Cliente producto carrito o precio inexistentes se rechazan sin escrituras parciales."""
        self.http("POST", "/api/caja/carritos", {"id_cliente": 999}, 404, code="customer_not_found")
        self.assertEqual(self.sql("SELECT count(*) FROM carritos"), "0")
        cart = self.open_cart()["carrito"]["id"]
        self.add(cart, product=999, status=404, code="product_not_found")
        self.add(999, status=404, code="cart_not_found")
        self.sql("DELETE FROM productos_precios WHERE id_producto=2")
        self.add(cart, product=2, status=422, code="price_not_found")
        self.assertEqual(self.sql("SELECT count(*) FROM productos_carritos"), "0")

    def test_client_cannot_supply_server_owned_fields(self):
        """El cliente no impone ID fecha estado precio promoción subtotal ni total del cierre."""
        for field, value in {"id":99,"fecha_inicio":"2020-01-01T00:00:00.000Z","estado":"cerrado","subtotal":1}.items():
            with self.subTest(field=field):
                self.http("POST", "/api/caja/carritos", {field:value}, 400)
        self.assertEqual(self.sql("SELECT count(*) FROM carritos"), "0")
        cart = self.open_cart()["carrito"]["id"]
        for field in ("precio", "id_precio", "id_descuento", "total"):
            with self.subTest(field=field):
                self.http("POST", f"/api/caja/carritos/{cart}/items", {"id_producto":1,"cantidad":1,field:1}, 400)
        self.assertEqual(self.sql("SELECT count(*) FROM productos_carritos"), "0")
        self.add(cart)
        self.http("POST", f"/api/caja/carritos/{cart}/cerrar", {"total": 1}, 400)
        self.assertEqual(self.sql("SELECT count(*) FROM tickets"), "0")

    def test_invalid_quantities_and_routes(self):
        """Cantidades inválidas y rutas malformadas no alteran el carrito."""
        cart = self.open_cart()["carrito"]["id"]
        for quantity in (0,-1):
            self.add(cart, quantity=quantity, status=422, code="quantity_must_be_positive")
        for quantity in (1.5,"2",None):
            self.add(cart, quantity=quantity, status=400)
        for path in ("/api/caja/carritos/abc/items", "/api/caja/carritos/1/unknown", "/api/caja-extra/carritos"):
            self.http("POST", path, {}, 404)
        self.http("GET", f"/api/caja/carritos/{cart}/cerrar", status=405)
        self.assertEqual(self.sql("SELECT count(*) FROM productos_carritos"), "0")

    def test_direct_crud_cannot_modify_operational_tables(self):
        """La protección del CRUD se aplica antes de validar cuerpos y alcanza ambas instancias."""
        for backend in (0,1):
            for entity in ("carritos","productos_carritos","tickets","tickets_productos"):
                for method in ("POST","PUT","DELETE"):
                    with self.subTest(backend=backend,entity=entity,method=method):
                        self.http(method, f"/api/{entity}" + ("?id=1" if method != "POST" else ""), {}, 405, backend)
                self.http("GET", f"/api/{entity}", backend=backend)
        self.assertEqual(self.sql("SELECT count(*) FROM carritos"), "0")

    def test_versions_are_append_only_and_not_retroactive(self):
        """El catálogo admite versiones futuras y rechaza modificaciones borrados y altas retroactivas."""
        future = instant(datetime.now(timezone.utc) + timedelta(days=1))
        for entity, row in (
            ("productos_precios", {"id":102,"id_producto":1,"vigencia_desde":future,"precio":210}),
            ("descuentos_cantidad", {"id":302,"id_producto":1,"vigencia_desde":future,"cantidad_llevar":2,"descuento_porcentaje":20,"activo":True}),
        ):
            with self.subTest(entity=entity):
                self.http("POST", f"/api/{entity}", row, 201)
                self.http("POST", f"/api/{entity}", {**row,"id":row["id"]+1,"vigencia_desde":"2020-01-02T00:00:00.000Z"}, 422, code="retroactive_version")
                self.http("PUT", f"/api/{entity}?id={row['id']}", {}, 405)
                self.http("DELETE", f"/api/{entity}?id={row['id']}", status=405)
                self.assertEqual(len(self.http("GET", f"/api/{entity}?id={row['id']}")), 1)

    def test_omitting_version_time_publishes_it_with_server_time(self):
        """Una versión sin fecha explícita toma la hora del servidor y conserva el tipo no nullable."""
        before = datetime.now(timezone.utc)-timedelta(seconds=1)
        for entity,row in (
            ("productos_precios",{"id":102,"id_producto":1,"precio":210}),
            ("descuentos_cantidad",{"id":302,"id_producto":1,"cantidad_llevar":2,"descuento_porcentaje":20,"activo":True}),
        ):
            value = self.http("POST",f"/api/{entity}",row,201)
            published = datetime.fromisoformat(value["vigencia_desde"].replace("Z","+00:00"))
            self.assertTrue(before <= published <= datetime.now(timezone.utc)+timedelta(seconds=1))

    def test_catalog_crud_remains_available(self):
        """Productos y clientes conservan altas cambios y bajas del catálogo."""
        for entity, row in (("productos",{"id":3,"nombre":"Pan","descripcion":"Unidad"}), ("clientes",{"id":3,"nombre":"Luis"})):
            self.http("POST", f"/api/{entity}", row, 201)
            self.http("PUT", f"/api/{entity}?id=3", {"nombre":"Nuevo"})
            self.assertEqual(self.http("GET", f"/api/{entity}?id=3")[0]["nombre"], "Nuevo")
            self.http("DELETE", f"/api/{entity}?id=3")

    def test_empty_or_cancelled_cart_cannot_close(self):
        """El cierre exige productos y un carrito abierto; cancelar no equivale a emitir ticket."""
        cart = self.open_cart()["carrito"]["id"]
        self.close_cart(cart, status=422, code="empty_cart")
        self.sql(f"UPDATE carritos SET estado='cancelado' WHERE id={cart}")
        self.close_cart(cart, status=409, code="cart_not_open")
        self.add(cart, status=409, code="cart_not_open")
        self.assertEqual(self.sql("SELECT count(*) FROM tickets"), "0")

    def test_close_snapshots_receipt_and_retries_after_restart(self):
        """Cerrar copia valores definitivos y un reintento tras reiniciar devuelve el mismo ticket."""
        cart = self.open_cart(1)["carrito"]["id"]
        self.add(cart, quantity=3)
        receipt = self.close_cart(cart, status=201)
        self.assertEqual((receipt["ticket"]["id_carrito"],receipt["ticket"]["id_cliente"],receipt["ticket"]["total"]), (cart,1,537))
        self.assertEqual(len(receipt["items"]),1)
        line = receipt["items"][0]
        self.assertEqual((line["id_producto"],line["cantidad"],line["precio_unitario"],line["importe_descuento"]), (1,3,199,60))
        self.assertEqual(line["id_ticket"], receipt["ticket"]["id"])
        self.assertEqual(self.http("GET",f"/api/caja/carritos/{cart}")["carrito"]["estado"], "cerrado")
        self.add(cart, status=409, code="cart_not_open")
        self.http("PUT",f"/api/caja/carritos/{cart}/items/1",{"cantidad":1},409,code="cart_not_open")
        self.http("DELETE",f"/api/caja/carritos/{cart}/items/1",status=409,code="cart_not_open")
        packaging.stop(self.processes[0])
        self.start_backend(0)
        self.assertEqual(self.close_cart(cart),receipt)
        self.assertEqual(self.sql("SELECT count(*) FROM tickets"), "1")

    def test_failure_in_second_receipt_line_rolls_back_entire_close(self):
        """Un fallo luego de escribir parte del ticket revierte ticket renglones y estado."""
        cart = self.open_cart()["carrito"]["id"]
        self.add(cart)
        before = self.add(cart, product=2)
        self.sql("""CREATE FUNCTION cashier_test_fail() RETURNS trigger LANGUAGE plpgsql AS $$
          BEGIN IF NEW.id_producto=2 THEN RAISE EXCEPTION 'private failure after first line'; END IF; RETURN NEW; END $$;
          CREATE TRIGGER cashier_test_fail BEFORE INSERT ON tickets_productos FOR EACH ROW EXECUTE FUNCTION cashier_test_fail();""")
        try:
            value = self.close_cart(cart, status=500)
            self.assertNotIn("private failure", json.dumps(value))
            self.assertEqual(self.sql("SELECT count(*) FROM tickets"), "0")
            self.assertEqual(self.sql("SELECT count(*) FROM tickets_productos"), "0")
            self.assertEqual(self.http("GET",f"/api/caja/carritos/{cart}"),before)
        finally:
            self.sql("DROP TRIGGER cashier_test_fail ON tickets_productos; DROP FUNCTION cashier_test_fail();")
        self.assertEqual(self.close_cart(cart,status=201)["ticket"]["total"],549)

    def test_line_and_subtotal_overflow_roll_back(self):
        """Desbordar el renglón o la suma del carrito devuelve 422 sin guardar el cambio."""
        self.sql("UPDATE productos_precios SET precio=9223372036854775807 WHERE id=101")
        cart = self.open_cart()["carrito"]["id"]
        self.add(cart, quantity=2, status=422, code="amount_overflow")
        self.assertEqual(self.sql("SELECT count(*) FROM productos_carritos"),"0")
        before = self.add(cart)
        self.add(cart, product=2, status=422, code="amount_overflow")
        self.assertEqual(self.http("GET",f"/api/caja/carritos/{cart}"),before)

    def test_quantity_overflow_rolls_back(self):
        """Sumar cantidades fuera de i64 no desborda ni modifica el renglón existente."""
        cart = self.open_cart()["carrito"]["id"]
        before = self.add(cart)
        self.add(cart, quantity=9223372036854775807, status=422, code="quantity_overflow")
        self.assertEqual(self.http("GET",f"/api/caja/carritos/{cart}"),before)

    @contextmanager
    def held_cart(self, cart):
        process = subprocess.Popen(["docker","exec","-i",self.container,"psql","-XAtq","-v","ON_ERROR_STOP=1",
                                    "-U","postgres","-d","supermercado"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, text=True, bufsize=1)
        try:
            process.stdin.write(f"BEGIN; DO $$ BEGIN PERFORM id FROM carritos WHERE id={cart} FOR UPDATE; END $$; SELECT 'LOCKED';\n")
            process.stdin.flush()
            deadline = time.monotonic()+10
            # DO no imprime el ID; solo LOCKED llega al buffer del lector.
            while True:
                if not select.select([process.stdout], [], [], max(0,deadline-time.monotonic()))[0]:
                    self.fail("No se pudo adquirir el bloqueo de prueba")
                line = process.stdout.readline().strip()
                if line == "LOCKED":
                    break
                if process.poll() is not None:
                    self.fail(process.stderr.read())
            yield
        finally:
            try:
                process.communicate("ROLLBACK;\n\\q\n",timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
                process.communicate()

    def wait_for_two_lock_waiters(self, futures):
        deadline = time.monotonic()+8
        while True:
            self.assertFalse(any(future.done() for future in futures), "Una operación ignoró el bloqueo del carrito")
            count = int(self.sql("SELECT count(*) FROM pg_stat_activity WHERE datname='supermercado' AND wait_event_type='Lock'"))
            if count >= 2:
                return
            self.assertLess(time.monotonic(),deadline,"Los dos backends no esperaron el mismo carrito")
            time.sleep(.05)

    def test_concurrent_closes_issue_exactly_one_ticket(self):
        """Dos cierres bloqueados en procesos distintos emiten un solo ticket y comparten resultado."""
        cart = self.open_cart()["carrito"]["id"]
        self.add(cart,quantity=3)
        with ThreadPoolExecutor(max_workers=2) as pool:
            with self.held_cart(cart):
                futures = [pool.submit(self.send,port,"POST",f"/api/caja/carritos/{cart}/cerrar",{}) for port in self.ports]
                self.wait_for_two_lock_waiters(futures)
            results = [future.result(timeout=15) for future in futures]
        self.assertEqual(sorted(status for status,_ in results),[200,201])
        self.assertEqual(results[0][1],results[1][1])
        self.assertEqual(self.sql("SELECT count(*) FROM tickets"),"1")
        self.assertEqual(self.sql("SELECT count(*) FROM tickets_productos"),"1")

    def test_concurrent_additions_do_not_lose_units(self):
        """Dos incrementos concurrentes se acumulan y recalculan el descuento del grupo completo."""
        cart = self.open_cart()["carrito"]["id"]
        self.add(cart)
        with ThreadPoolExecutor(max_workers=2) as pool:
            with self.held_cart(cart):
                futures = [pool.submit(self.send,port,"POST",f"/api/caja/carritos/{cart}/items",{"id_producto":1,"cantidad":1}) for port in self.ports]
                self.wait_for_two_lock_waiters(futures)
            results = [future.result(timeout=15) for future in futures]
        self.assertEqual([status for status,_ in results],[200,200])
        final = self.http("GET",f"/api/caja/carritos/{cart}")
        self.assertEqual((final["items"][0]["cantidad"],final["subtotal"]),(3,537))

    def test_addition_and_close_share_the_same_lock(self):
        """Agregar y cerrar se serializan sin incorporar renglones después de emitir el ticket."""
        cart = self.open_cart()["carrito"]["id"]
        self.add(cart)
        with ThreadPoolExecutor(max_workers=2) as pool:
            with self.held_cart(cart):
                close = pool.submit(self.send,self.ports[0],"POST",f"/api/caja/carritos/{cart}/cerrar",{})
                add = pool.submit(self.send,self.ports[1],"POST",f"/api/caja/carritos/{cart}/items",{"id_producto":1,"cantidad":1})
                self.wait_for_two_lock_waiters([close,add])
            closed,added = close.result(timeout=15),add.result(timeout=15)
        self.assertEqual(closed[0],201)
        self.assertIn(added[0],(200,409))
        quantity = 2 if added[0]==200 else 1
        self.assertEqual(closed[1]["items"][0]["cantidad"],quantity)
        self.assertEqual(closed[1]["ticket"]["total"],quantity*199)
        self.assertEqual(int(self.sql("SELECT cantidad FROM productos_carritos")),quantity)


    @contextmanager
    def serialization_fault(self, table, failures=1, deferred=False):
        # La secuencia cuenta intentos aunque la transacción haga rollback.
        # El disparador existe únicamente en la base descartable de este test.
        timing = "CREATE CONSTRAINT TRIGGER" if deferred else "CREATE TRIGGER"
        after = "AFTER" if deferred else "BEFORE"
        deferral = "DEFERRABLE INITIALLY DEFERRED" if deferred else ""
        self.sql(f"""CREATE SEQUENCE cashier_retry_probe;
            CREATE FUNCTION cashier_retry_probe() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              IF nextval('cashier_retry_probe') <= {failures} THEN
                RAISE EXCEPTION USING ERRCODE='40001', MESSAGE='private serialization probe';
              END IF;
              RETURN NEW;
            END $$;
            {timing} cashier_retry_probe {after} INSERT ON {table} {deferral}
              FOR EACH ROW EXECUTE FUNCTION cashier_retry_probe();""")
        try:
            yield
        finally:
            self.sql(f"DROP TRIGGER cashier_retry_probe ON {table}; DROP FUNCTION cashier_retry_probe(); DROP SEQUENCE cashier_retry_probe;")

    def test_serializable_is_used_for_cashier_writes_and_publications(self):
        """Caja y publicación escriben bajo SERIALIZABLE, sin cambiar el CRUD de catálogo."""
        tables = ("carritos", "productos_carritos", "tickets", "tickets_productos", "productos_precios", "descuentos_cantidad")
        self.sql("""CREATE FUNCTION cashier_isolation_probe() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              IF current_setting('transaction_isolation') <> 'serializable' THEN
                RAISE EXCEPTION 'cashier requires serializable';
              END IF;
              IF TG_OP='DELETE' THEN RETURN OLD; END IF;
              RETURN NEW;
            END $$;""")
        installed = []
        try:
            for table in tables:
                self.sql(f"CREATE TRIGGER cashier_isolation_probe BEFORE INSERT OR UPDATE OR DELETE ON {table} FOR EACH ROW EXECUTE FUNCTION cashier_isolation_probe()")
                installed.append(table)
            cart = self.open_cart()["carrito"]["id"]
            self.add(cart)
            self.http("PUT", f"/api/caja/carritos/{cart}/items/1", {"cantidad": 2})
            self.http("DELETE", f"/api/caja/carritos/{cart}/items/1")
            self.add(cart, quantity=3)
            self.close_cart(cart, status=201)
            self.http("POST", "/api/productos_precios", {"id": 102, "id_producto": 1, "precio": 999}, 201)
            self.http("POST", "/api/descuentos_cantidad", {"id": 302, "id_producto": 1, "cantidad_llevar": 3, "descuento_porcentaje": 50, "activo": True}, 201)
        finally:
            for table in installed:
                self.sql(f"DROP TRIGGER cashier_isolation_probe ON {table}")
            self.sql("DROP FUNCTION cashier_isolation_probe()")

    def test_serializable_retry_keeps_opening_conditions_after_remove_and_readd(self):
        """Quitar y volver a agregar con reintento conserva precios y promociones de la apertura."""
        cart = self.open_cart()["carrito"]["id"]
        self.add(cart, quantity=3)
        self.http("DELETE", f"/api/caja/carritos/{cart}/items/1")
        self.http("POST", "/api/productos_precios", {"id": 102, "id_producto": 1, "precio": 999}, 201)
        self.http("POST", "/api/descuentos_cantidad", {"id": 302, "id_producto": 1, "cantidad_llevar": 3, "descuento_porcentaje": 50, "activo": True}, 201)
        with self.serialization_fault("productos_carritos"):
            value = self.add(cart, quantity=3)
            self.assertEqual(self.sql("SELECT last_value FROM cashier_retry_probe"), "2")
        self.assertEqual((value["items"][0]["id_precio"], value["items"][0]["id_descuento"], value["subtotal"]), (101, 301, 537))
        self.assertEqual(self.sql("SELECT count(*) FROM productos_carritos"), "1")
        new = self.open_cart(backend=1)["carrito"]["id"]
        current = self.add(new, quantity=3, backend=1)
        self.assertEqual((current["items"][0]["id_precio"], current["items"][0]["id_descuento"]), (102, 302))

    def test_serializable_commit_retry_issues_one_ticket(self):
        """Un 40001 al confirmar el cierre revierte todo y termina con un solo ticket."""
        cart = self.open_cart()["carrito"]["id"]
        self.add(cart, quantity=3)
        with self.serialization_fault("tickets_productos", deferred=True):
            receipt = self.close_cart(cart, status=201)
            self.assertEqual(self.sql("SELECT last_value FROM cashier_retry_probe"), "2")
        self.assertEqual(receipt["ticket"]["total"], 537)
        self.assertEqual(self.close_cart(cart, backend=1), receipt)
        self.assertEqual(self.sql("SELECT count(*) FROM tickets"), "1")
        self.assertEqual(self.sql("SELECT count(*) FROM tickets_productos"), "1")
        self.assertEqual(self.http("GET", f"/api/caja/carritos/{cart}")["carrito"]["estado"], "cerrado")

    def test_serializable_publication_retries_prices_and_promotions(self):
        """Publicar reintenta 40001 antes de responder y no modifica carritos anteriores."""
        for entity, row in (
            ("productos_precios", {"id": 102, "id_producto": 1, "precio": 999}),
            ("descuentos_cantidad", {"id": 302, "id_producto": 1, "cantidad_llevar": 3, "descuento_porcentaje": 50, "activo": True}),
        ):
            with self.subTest(entity=entity):
                self.setUp()
                cart = self.open_cart()["carrito"]["id"]
                with self.serialization_fault(entity):
                    published = self.http("POST", f"/api/{entity}", row, 201)
                    self.assertEqual(self.sql("SELECT last_value FROM cashier_retry_probe"), "2")
                self.assertEqual(published["id"], row["id"])
                self.assertEqual(self.sql(f"SELECT count(*) FROM {entity} WHERE id={row['id']}"), "1")
                old = self.add(cart, quantity=3)
                self.assertEqual((old["items"][0]["id_precio"], old["items"][0]["id_descuento"], old["subtotal"]), (101, 301, 537))

    def test_serializable_exhaustion_is_bounded_and_preserves_cart(self):
        """Tres intentos fallidos devuelven 503 sin filtrar SQL ni guardar cambios parciales."""
        cart = self.open_cart()["carrito"]["id"]
        before = self.http("GET", f"/api/caja/carritos/{cart}")
        with self.serialization_fault("productos_carritos", failures=99):
            failure = self.add(cart, status=503, code="transaction_conflict")
            self.assertEqual(self.sql("SELECT last_value FROM cashier_retry_probe"), "3")
            self.assertNotIn("private serialization", json.dumps(failure))
            self.assertNotIn("40001", json.dumps(failure))
        self.assertEqual(self.http("GET", f"/api/caja/carritos/{cart}"), before)
        self.assertEqual(self.sql("SELECT count(*) FROM productos_carritos"), "0")
        self.assertEqual(self.add(cart)["items"][0]["cantidad"], 1)

    @contextmanager
    def paused_opening(self):
        # La apertura queda detenida inmediatamente antes de INSERT; la publicación
        # puede comenzar y tomar su snapshot mientras espera el calendario.
        self.sql("""CREATE FUNCTION cashier_opening_gate() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN PERFORM pg_advisory_xact_lock(1937076325, 90); RETURN NEW; END $$;
            CREATE TRIGGER cashier_opening_gate BEFORE INSERT ON carritos
            FOR EACH ROW EXECUTE FUNCTION cashier_opening_gate();""")
        process = subprocess.Popen(["docker", "exec", "-i", self.container, "psql", "-XAtq", "-v", "ON_ERROR_STOP=1",
                                    "-U", "postgres", "-d", "supermercado"], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
        try:
            process.stdin.write("BEGIN; DO $$ BEGIN PERFORM pg_advisory_xact_lock(1937076325,90); END $$; SELECT 'LOCKED';\n")
            process.stdin.flush()
            if not select.select([process.stdout], [], [], 10)[0]:
                self.fail("No se pudo pausar la apertura")
            self.assertEqual(process.stdout.readline().strip(), "LOCKED")
            yield
        finally:
            try:
                process.communicate("ROLLBACK;\n\\q\n", timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
                process.communicate()
            # Los requests todavía pueden estar retomando el INSERT. La función se
            # retira cuando el método de prueba ya reunió ambas respuestas.

    def assert_opening_publication_order(self, entity, row):
        # Un reloj adelantado ya persistido hace observable el snapshot obsoleto:
        # una publicación que no ve la nueva apertura repetiría el mismo milisegundo.
        self.sql("INSERT INTO carritos VALUES (900,'2099-01-01T00:00:00Z','abierto',NULL)")
        try:
            with ThreadPoolExecutor(max_workers=2) as pool:
                with self.paused_opening():
                    opening = pool.submit(self.send, self.ports[0], "POST", "/api/caja/carritos", {})
                    deadline = time.monotonic() + 8
                    while int(self.sql("SELECT count(*) FROM pg_stat_activity WHERE datname='supermercado' AND wait_event_type='Lock'")) < 1:
                        self.assertFalse(opening.done(), "La apertura no alcanzó el punto de sincronización")
                        self.assertLess(time.monotonic(), deadline)
                        time.sleep(.05)
                    publication = pool.submit(self.send, self.ports[1], "POST", f"/api/{entity}", row)
                    self.wait_for_two_lock_waiters([opening, publication])
                opened_status, opened = opening.result(timeout=15)
                published_status, published = publication.result(timeout=15)
            self.assertEqual(opened_status, 201, opened)
            self.assertEqual(published_status, 201, published)
            self.assertGreater(published["vigencia_desde"], opened["carrito"]["fecha_inicio"])
            old = self.add(opened["carrito"]["id"], quantity=3)
            self.assertEqual((old["items"][0]["id_precio"], old["items"][0]["id_descuento"], old["subtotal"]), (101, 301, 537))
            self.http("DELETE", f"/api/caja/carritos/{opened['carrito']['id']}/items/1")
            repeated = self.add(opened["carrito"]["id"], quantity=3)
            self.assertEqual(repeated["items"], old["items"])
        finally:
            self.sql("DROP TRIGGER IF EXISTS cashier_opening_gate ON carritos; DROP FUNCTION IF EXISTS cashier_opening_gate()")

    def test_serializable_opening_and_price_publication_keep_the_cutoff(self):
        """La publicación concurrente de un precio no usa un corte anterior a una apertura ya confirmada."""
        self.assert_opening_publication_order("productos_precios", {"id": 102, "id_producto": 1, "precio": 999})

    def test_serializable_opening_and_promotion_publication_keep_the_cutoff(self):
        """La publicación concurrente de una promoción tampoco altera las condiciones del carrito abierto."""
        self.assert_opening_publication_order("descuentos_cantidad", {"id": 302, "id_producto": 1, "cantidad_llevar": 3, "descuento_porcentaje": 50, "activo": True})


if __name__ == "__main__":
    unittest.main(argv=[__file__, *packaging.TEST_ARGS])
