import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'account_pages.dart';

const supabaseUrl = 'https://ivojohpkneiovbwqzjkv.supabase.co';
const supabasePublishableKey = 'sb_publishable_HeVX-_pSfGNrjdjBWSSuCg_Tli0NXpB';

Uri _validatedSupabaseEndpoint() {
  // Fail early if a future edit accidentally introduces whitespace or a malformed host.
  if (supabaseUrl.trim() != supabaseUrl || RegExp(r'\s').hasMatch(supabaseUrl)) {
    throw StateError('Supabase URL contains whitespace');
  }
  final endpoint = Uri.parse(supabaseUrl);
  if (endpoint.scheme != 'https' ||
      endpoint.host != 'ivojohpkneiovbwqzjkv.supabase.co' ||
      endpoint.hasPort ||
      endpoint.path.isNotEmpty) {
    throw StateError('Supabase URL is not the expected project endpoint');
  }
  return endpoint;
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final endpoint = _validatedSupabaseEndpoint();
  // Safe diagnostic: host only; never print the API key.
  debugPrint('Algendy Group Supabase host: ${endpoint.host}');
  await Supabase.initialize(url: endpoint.toString(), anonKey: supabasePublishableKey);
  StoreDb.instance.activeStoreId = await (const FlutterSecureStorage()).read(key:'store_id');
  await StoreDb.instance.init();
  await StoreDb.instance.seedExistingRows();
  SyncCoordinator.instance.start();
  runApp(const StoreApp());
}

const navy = Color(0xFF17365D);
const bg = Color(0xFFF4F7FB);
const green = Color(0xFF23865A);
const orange = Color(0xFFB96B24);
int _arabicLetterOrder(int rune) {
  const letters = 'ابتثجحخدذرزسشصضطظعغفقكلمنهوي';
  const normalized = <int, String>{
    0x0622: 'ا', 0x0623: 'ا', 0x0625: 'ا', 0x0671: 'ا',
    0x0629: 'ه', 0x0649: 'ي', 0x0624: 'و', 0x0626: 'ي',
  };
  final char = String.fromCharCode(rune);
  final value = normalized[rune] ?? char;
  final index = letters.indexOf(value);
  return index < 0 ? 1000 + rune : index;
}

int compareArabicNames(String first, String second) {
  final a = first.trim().toLowerCase().runes.toList();
  final b = second.trim().toLowerCase().runes.toList();
  final length = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < length; i++) {
    final left = _arabicLetterOrder(a[i]);
    final right = _arabicLetterOrder(b[i]);
    if (left != right) return left.compareTo(right);
  }
  return a.length.compareTo(b.length);
}
String _newUuid() { final r=math.Random.secure(); final b=List<int>.generate(16,(_)=>r.nextInt(256)); b[6]=(b[6]&0x0f)|0x40; b[8]=(b[8]&0x3f)|0x80; final h=b.map((x)=>x.toRadixString(16).padLeft(2,'0')).join(); return '${h.substring(0,8)}-${h.substring(8,12)}-${h.substring(12,16)}-${h.substring(16,20)}-${h.substring(20)}'; }
String money(num n) => '${n.toStringAsFixed(n % 1 == 0 ? 0 : 2)} ج.م';
String dateTime(String s) { try { return DateFormat('dd/MM/yyyy - hh:mm a', 'ar').format(DateTime.parse(s)); } catch (_) { return s; } }

class StoreDb {
  StoreDb._();
  static final instance = StoreDb._();
  Database? db;
  String? activeStoreId;

  Future<void> _createSyncOutbox(DatabaseExecutor executor) async {
    await executor.execute('''
      CREATE TABLE IF NOT EXISTS sync_outbox(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        event_id TEXT NOT NULL UNIQUE,
        entity_type TEXT NOT NULL,
        entity_id TEXT NOT NULL,
        operation TEXT NOT NULL CHECK(operation IN ('upsert','delete')),
        payload TEXT NOT NULL,
        created_at TEXT NOT NULL,
        sent_at TEXT,
        attempts INTEGER NOT NULL DEFAULT 0,
        last_error TEXT
      )
    ''');
    await executor.execute("CREATE TABLE IF NOT EXISTS sync_id_map(source_device_id TEXT NOT NULL, entity_type TEXT NOT NULL, remote_id TEXT NOT NULL, local_id INTEGER NOT NULL, PRIMARY KEY(source_device_id,entity_type,remote_id))");
    await executor.execute("INSERT OR IGNORE INTO settings(k,v) VALUES('sync_apply','0')");
    const specs = <String, List<String>>{
      'products': ['id','name','qty','retail','wholesale','cost_price'],
      'logs': ['id','kind','product','qty','price','old_retail','new_retail','old_wholesale','new_wholesale','total','created_at','invoice_id'],
      'invoices': ['id','kind','sale_type','customer_name','customer_phone','total','cost_total','created_at','status','invoice_name'],
      'invoice_items': ['id','invoice_id','product_id','product_name','qty','unit_price','unit_cost','unit_wholesale','line_total','old_retail','old_wholesale','new_retail','new_wholesale'],
      'cash_movements': ['id','kind','reason','amount','created_at'],
    };
    String eventId() => "lower(hex(randomblob(4))) || '-' || lower(hex(randomblob(2))) || '-4' || substr(lower(hex(randomblob(2))),2) || '-' || substr('89ab', abs(random()) % 4 + 1, 1) || substr(lower(hex(randomblob(2))),2) || '-' || lower(hex(randomblob(6)))";
    for (final entry in specs.entries) {
      final table = entry.key, columns = entry.value;
      String jsonValue(String column, String row) {
        final textColumns = <String>{'name','kind','product','created_at','sale_type','customer_name','customer_phone','status','invoice_name','product_name','reason'};
        final value = '$row.$column';
        if (!textColumns.contains(column)) return "COALESCE(CAST($value AS TEXT),'null')";
        final escaped = "replace(replace(replace(replace(CAST($value AS TEXT), char(92), char(92)||char(92)), char(34), char(92)||char(34)), char(10), char(92)||'n'), char(13), char(92)||'r')";
        return "CASE WHEN $value IS NULL THEN 'null' ELSE char(34)||$escaped||char(34) END";
      }
      String jsonObject(List<String> names, String row, {bool previousQty = false}) {
        final pairs = <String>[];
        for (final name in names) { pairs.add("char(34)||'$name'||char(34)||':'||${jsonValue(name,row)}"); }
        if (previousQty) pairs.add("char(34)||'previous_qty'||char(34)||':'||COALESCE(CAST(OLD.qty AS TEXT),'null')");
        return "('{' || ${pairs.join(" || ',' || ")} || '}')";
      }
      final newJson = jsonObject(columns, 'NEW');
      final updateJson = jsonObject(columns, 'NEW', previousQty: table == 'products');
      final oldJson = jsonObject(columns, 'OLD');
      final idColumn = columns.first;
      await executor.execute('DROP TRIGGER IF EXISTS sync_${table}_insert');
      await executor.execute('DROP TRIGGER IF EXISTS sync_${table}_update');
      await executor.execute('DROP TRIGGER IF EXISTS sync_${table}_delete');
      await executor.execute('''
        CREATE TRIGGER sync_${table}_insert AFTER INSERT ON $table WHEN COALESCE((SELECT v FROM settings WHERE k='sync_apply'),'0') <> '1' BEGIN
          INSERT INTO sync_outbox(event_id,entity_type,entity_id,operation,payload,created_at)
          VALUES (${eventId()},'$table',CAST(NEW.$idColumn AS TEXT),'upsert',$newJson,strftime('%Y-%m-%dT%H:%M:%fZ','now'));
        END
      ''');
      await executor.execute('''
        CREATE TRIGGER sync_${table}_update AFTER UPDATE ON $table WHEN COALESCE((SELECT v FROM settings WHERE k='sync_apply'),'0') <> '1' BEGIN
          INSERT INTO sync_outbox(event_id,entity_type,entity_id,operation,payload,created_at)
          VALUES (${eventId()},'$table',CAST(NEW.$idColumn AS TEXT),'upsert',$updateJson,strftime('%Y-%m-%dT%H:%M:%fZ','now'));
        END
      ''');
      await executor.execute('''
        CREATE TRIGGER sync_${table}_delete AFTER DELETE ON $table WHEN COALESCE((SELECT v FROM settings WHERE k='sync_apply'),'0') <> '1' BEGIN
          INSERT INTO sync_outbox(event_id,entity_type,entity_id,operation,payload,created_at)
          VALUES (${eventId()},'$table',CAST(OLD.$idColumn AS TEXT),'delete',$oldJson,strftime('%Y-%m-%dT%H:%M:%fZ','now'));
        END
      ''');
    }
  }

  Future<List<Map<String, Object?>>> pendingSyncEvents({int limit = 100}) async {
    final safeLimit = limit.clamp(1, 500).toInt();
    return d.query('sync_outbox', where: 'sent_at IS NULL', orderBy: 'id ASC', limit: safeLimit);
  }

  Future<void> markSyncEventsSent(List<String> eventIds) async {
    if (eventIds.isEmpty) return;
    await d.transaction((txn) async {
      final now = DateTime.now().toUtc().toIso8601String();
      for (final eventId in eventIds) {
        await txn.update('sync_outbox', {'sent_at': now, 'last_error': null},
            where: 'event_id = ? AND sent_at IS NULL', whereArgs: [eventId]);
      }
    });
  }

  Future<void> recordSyncEventFailure(String eventId, String message) async {
    final safeMessage = message.substring(0, message.length > 500 ? 500 : message.length);
    await d.rawUpdate(
      'UPDATE sync_outbox SET attempts = attempts + 1, last_error = ? WHERE event_id = ? AND sent_at IS NULL',
      [safeMessage, eventId],
    );
  }

  Future<void> seedExistingRows() async {
    // Versioned marker lets already-created stores seed their existing local
    // rows once after upgrading, even if an older build set sync_seeded early.
    final state = await d.query('settings', where:'k=?', whereArgs:['sync_seeded_v2'], limit:1);
    if (state.isNotEmpty && state.first['v'] == '1') return;
    for (final table in ['products','invoices','invoice_items','logs','cash_movements']) {
      final rows = await d.query(table);
      for (final row in rows) {
        await d.insert('sync_outbox', {
          'event_id': _newUuid(),
          'entity_type': table,
          'entity_id': row['id'].toString(),
          'operation': 'upsert',
          'payload': jsonEncode(row),
          'created_at': DateTime.now().toUtc().toIso8601String(),
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    }
    await d.insert('settings', {'k':'sync_seeded_v2','v':'1'}, conflictAlgorithm:ConflictAlgorithm.replace);
  }

  Future<void> applyRemoteSyncEvent(Map<String,Object?> event) async {
    final table = event['entity_type']?.toString() ?? '';
    final source = event['device_id']?.toString() ?? '';
    final remoteId = event['entity_id']?.toString() ?? '';
    final operation = event['operation']?.toString() ?? '';
    final payload = Map<String,Object?>.from(event['payload'] as Map? ?? const {});
    const allowed = {'products','invoices','invoice_items','logs','cash_movements'};
    if (!allowed.contains(table) || source.isEmpty || remoteId.isEmpty) return;

    await d.transaction((txn) async {
      await txn.update('settings', {'v':'1'}, where:'k=?', whereArgs:['sync_apply']);
      final mapped = await txn.query('sync_id_map',
        where:'source_device_id=? AND entity_type=? AND remote_id=?',
        whereArgs:[source,table,remoteId], limit:1);
      int? localId = mapped.isEmpty ? null : mapped.first['local_id'] as int?;

      if (operation == 'delete') {
        if (localId != null) {
          if (table == 'invoices') {
            await txn.delete('invoice_items',where:'invoice_id=?',whereArgs:[localId]);
            await txn.delete('logs',where:'invoice_id=?',whereArgs:[localId]);
            await txn.delete('cash_movements',where:'reason=?',whereArgs:['مبيعات فاتورة رقم $localId']);
          }
          await txn.delete(table,where:'id=?',whereArgs:[localId]);
          await txn.delete('sync_id_map',where:'source_device_id=? AND entity_type=? AND remote_id=?',whereArgs:[source,table,remoteId]);
        }
        await txn.update('settings', {'v':'0'}, where:'k=?', whereArgs:['sync_apply']);
        return;
      }
      if (operation != 'upsert') {
        await txn.update('settings', {'v':'0'}, where:'k=?', whereArgs:['sync_apply']);
        return;
      }

      if (table == 'products') {
        final name = payload['name']?.toString() ?? '';
        if (localId == null && name.isNotEmpty) {
          final same = await txn.query('products',columns:['id'],where:'name=? COLLATE NOCASE',whereArgs:[name],limit:1);
          if (same.isNotEmpty) localId = same.first['id'] as int;
        }
        final values = <String,Object?>{
          'name':name,'qty':payload['qty'] ?? 0,'retail':payload['retail'] ?? 0,
          'wholesale':payload['wholesale'] ?? 0,'cost_price':payload['cost_price'] ?? 0,
        };
        if (localId == null) localId = await txn.insert('products',values);
        else await txn.update('products',values,where:'id=?',whereArgs:[localId]);
      } else if (table == 'invoices') {
        final values = <String,Object?>{
          'kind':payload['kind'] ?? 'بيع','sale_type':payload['sale_type'],
          'customer_name':payload['customer_name'] ?? '',
          'customer_phone':payload['customer_phone'] ?? '',
          'total':payload['total'] ?? 0,'cost_total':payload['cost_total'] ?? 0,
          'created_at':payload['created_at'] ?? DateTime.now().toIso8601String(),
          'status':payload['status'] ?? 'active','invoice_name':payload['invoice_name'] ?? '',
        };
        if (localId == null) localId = await txn.insert('invoices',values);
        else await txn.update('invoices',values,where:'id=?',whereArgs:[localId]);
      } else if (table == 'invoice_items') {
        final invoiceRemote = payload['invoice_id']?.toString() ?? '';
        final productRemote = payload['product_id']?.toString() ?? '';
        final invoiceMap = await txn.query('sync_id_map',where:'source_device_id=? AND entity_type=? AND remote_id=?',whereArgs:[source,'invoices',invoiceRemote],limit:1);
        if (invoiceMap.isEmpty) throw Exception('الفاتورة المرتبطة بالصنف لم تصل بعد');
        var productMap = await txn.query('sync_id_map',where:'source_device_id=? AND entity_type=? AND remote_id=?',whereArgs:[source,'products',productRemote],limit:1);
        int? productLocalId = productMap.isEmpty ? null : productMap.first['local_id'] as int?;
        if (productLocalId == null) {
          final same = await txn.query('products',columns:['id'],where:'name=? COLLATE NOCASE',whereArgs:[payload['product_name']],limit:1);
          if (same.isEmpty) throw Exception('الصنف المرتبط بالفاتورة غير موجود');
          productLocalId = same.first['id'] as int;
          await txn.insert('sync_id_map',{'source_device_id':source,'entity_type':'products','remote_id':productRemote,'local_id':productLocalId},conflictAlgorithm:ConflictAlgorithm.replace);
        }
        final values = <String,Object?>{
          'invoice_id':invoiceMap.first['local_id'],'product_id':productLocalId,
          'product_name':payload['product_name'] ?? '','qty':payload['qty'] ?? 0,
          'unit_price':payload['unit_price'] ?? 0,'unit_cost':payload['unit_cost'] ?? 0,
          'unit_wholesale':payload['unit_wholesale'] ?? 0,'line_total':payload['line_total'] ?? 0,
          'old_retail':payload['old_retail'],'old_wholesale':payload['old_wholesale'],
          'new_retail':payload['new_retail'],'new_wholesale':payload['new_wholesale'],
        };
        if (localId == null) localId = await txn.insert('invoice_items',values);
        else await txn.update('invoice_items',values,where:'id=?',whereArgs:[localId]);
      } else if (table == 'logs') {
        int? invoiceLocalId;
        final invoiceRemote = payload['invoice_id']?.toString() ?? '';
        if (invoiceRemote.isNotEmpty && invoiceRemote != 'null') {
          final invoiceMap = await txn.query('sync_id_map',where:'source_device_id=? AND entity_type=? AND remote_id=?',whereArgs:[source,'invoices',invoiceRemote],limit:1);
          if (invoiceMap.isNotEmpty) invoiceLocalId = invoiceMap.first['local_id'] as int?;
        }
        final values = <String,Object?>{
          'kind':payload['kind'] ?? '','product':payload['product'] ?? '',
          'qty':payload['qty'] ?? 0,'price':payload['price'] ?? 0,
          'old_retail':payload['old_retail'],'new_retail':payload['new_retail'],
          'old_wholesale':payload['old_wholesale'],'new_wholesale':payload['new_wholesale'],
          'total':payload['total'] ?? 0,
          'created_at':payload['created_at'] ?? DateTime.now().toIso8601String(),
          'invoice_id':invoiceLocalId,
        };
        if (localId == null) localId = await txn.insert('logs',values);
        else await txn.update('logs',values,where:'id=?',whereArgs:[localId]);
      } else if (table == 'cash_movements') {
        final values = <String,Object?>{
          'kind':payload['kind'] ?? 'داخل','reason':payload['reason'] ?? '',
          'amount':payload['amount'] ?? 0,
          'created_at':payload['created_at'] ?? DateTime.now().toIso8601String(),
        };
        if (localId == null) localId = await txn.insert('cash_movements',values);
        else await txn.update('cash_movements',values,where:'id=?',whereArgs:[localId]);
      }
      if (localId != null) {
        await txn.insert('sync_id_map',{'source_device_id':source,'entity_type':table,'remote_id':remoteId,'local_id':localId},conflictAlgorithm:ConflictAlgorithm.replace);
      }
      await txn.update('settings', {'v':'0'}, where:'k=?', whereArgs:['sync_apply']);
    });
  }

  Future<void> init() async {
    final path = await databaseFilePath;
    db = await openDatabase(path, version: 9, onCreate: (d, v) async {
      await d.execute('''CREATE TABLE products(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL COLLATE NOCASE UNIQUE, qty INTEGER NOT NULL DEFAULT 0, retail REAL NOT NULL DEFAULT 0, wholesale REAL NOT NULL DEFAULT 0, cost_price REAL NOT NULL DEFAULT 0)''');
      await d.execute('''CREATE TABLE logs(id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, product TEXT NOT NULL, qty INTEGER NOT NULL DEFAULT 0, price REAL NOT NULL DEFAULT 0, old_retail REAL, new_retail REAL, old_wholesale REAL, new_wholesale REAL, total REAL NOT NULL DEFAULT 0, created_at TEXT NOT NULL, invoice_id INTEGER)''');
      await d.execute('''CREATE TABLE settings(k TEXT PRIMARY KEY, v TEXT NOT NULL)''');
      await d.insert('settings', {'k':'purchase_pin','v':''});
await d.execute('''CREATE TABLE invoices(id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, sale_type TEXT, customer_name TEXT NOT NULL DEFAULT '', customer_phone TEXT NOT NULL DEFAULT '', total REAL NOT NULL DEFAULT 0, cost_total REAL NOT NULL DEFAULT 0, created_at TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'active', invoice_name TEXT NOT NULL DEFAULT '')''');
await d.execute('''CREATE TABLE invoice_items(id INTEGER PRIMARY KEY AUTOINCREMENT, invoice_id INTEGER NOT NULL, product_id INTEGER NOT NULL, product_name TEXT NOT NULL, qty INTEGER NOT NULL, unit_price REAL NOT NULL, unit_cost REAL NOT NULL DEFAULT 0, unit_wholesale REAL NOT NULL DEFAULT 0, line_total REAL NOT NULL, old_retail REAL, old_wholesale REAL, new_retail REAL, new_wholesale REAL, FOREIGN KEY(invoice_id) REFERENCES invoices(id))''');
await d.execute('''CREATE TABLE cash_movements(id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, reason TEXT NOT NULL, amount REAL NOT NULL, created_at TEXT NOT NULL)''');
      await _createSyncOutbox(d);
    }, onUpgrade: (d, oldVersion, newVersion) async {
      if (oldVersion < 2) {
        await d.execute('ALTER TABLE products ADD COLUMN cost_price REAL NOT NULL DEFAULT 0');
        await d.execute('ALTER TABLE logs ADD COLUMN invoice_id INTEGER');
        await d.execute('''CREATE TABLE invoices(id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, sale_type TEXT, customer_name TEXT NOT NULL DEFAULT '', customer_phone TEXT NOT NULL DEFAULT '', total REAL NOT NULL DEFAULT 0, cost_total REAL NOT NULL DEFAULT 0, created_at TEXT NOT NULL)''');
        await d.execute('''CREATE TABLE invoice_items(id INTEGER PRIMARY KEY AUTOINCREMENT, invoice_id INTEGER NOT NULL, product_id INTEGER NOT NULL, product_name TEXT NOT NULL, qty INTEGER NOT NULL, unit_price REAL NOT NULL, unit_cost REAL NOT NULL DEFAULT 0, line_total REAL NOT NULL, FOREIGN KEY(invoice_id) REFERENCES invoices(id))''');
        await d.execute('''CREATE TABLE cash_movements(id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, reason TEXT NOT NULL, amount REAL NOT NULL, created_at TEXT NOT NULL)''');
      }
      if (oldVersion < 3) {
        await d.execute("ALTER TABLE invoices ADD COLUMN status TEXT NOT NULL DEFAULT 'active'");
        await d.execute('ALTER TABLE invoice_items ADD COLUMN old_retail REAL');
        await d.execute('ALTER TABLE invoice_items ADD COLUMN old_wholesale REAL');
        await d.execute('ALTER TABLE invoice_items ADD COLUMN new_retail REAL');
        await d.execute('ALTER TABLE invoice_items ADD COLUMN new_wholesale REAL');
      }
      if (oldVersion < 9) await _createSyncOutbox(d);
      if (oldVersion < 5) {
        await d.execute("UPDATE settings SET v='' WHERE k='purchase_pin' AND v='1234'");
        await d.insert('settings', {'k':'purchase_pin','v':''}, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      if (oldVersion < 6) await d.execute("ALTER TABLE invoices ADD COLUMN invoice_name TEXT NOT NULL DEFAULT ''");
      if (oldVersion < 7) {
        await d.execute('ALTER TABLE invoice_items ADD COLUMN unit_wholesale REAL NOT NULL DEFAULT 0');
        await d.execute("UPDATE invoice_items SET unit_wholesale=COALESCE(old_wholesale,(SELECT wholesale FROM products WHERE products.id=invoice_items.product_id),0) WHERE unit_wholesale=0");
        await d.execute('DROP TRIGGER IF EXISTS sync_invoice_items_insert');
        await d.execute('DROP TRIGGER IF EXISTS sync_invoice_items_update');
        await d.execute('DROP TRIGGER IF EXISTS sync_invoice_items_delete');
        await _createSyncOutbox(d);
      }
    });
  }
  Future<String> get databaseFilePath async => p.join(await getDatabasesPath(), activeStoreId == null ? 'store_manager_v1.db' : 'store_manager_' + activeStoreId! + '.db');

  Future<void> switchStore(String storeId, {required bool migrateLocalData}) async {
    if (activeStoreId == storeId && db != null) return;
    final oldPath = await databaseFilePath;
    if (db != null) { await db!.close(); db = null; }
    activeStoreId = storeId;
    final newPath = await databaseFilePath;
    var copiedLocalDatabase = false;
    if (migrateLocalData && oldPath != newPath && !await File(newPath).exists() && await File(oldPath).exists()) {
      await File(oldPath).copy(newPath);
      copiedLocalDatabase = true;
    }
    await init();
    // The pre-account database may already have been marked seeded before it
    // was associated with a store. Re-seed its existing rows into this store.
    if (copiedLocalDatabase) {
      await d.delete('settings', where: "k IN ('sync_seeded','sync_seeded_v2','sync_last_seq')");
    }
    await seedExistingRows();
  }
  Database get d => db!;
  Future<List<Map<String,Object?>>> products([String query = '']) async => d.query('products', where: query.trim().isEmpty ? null : 'name LIKE ?', whereArgs: query.trim().isEmpty ? null : ['%${query.trim()}%'], orderBy: 'name COLLATE NOCASE ASC');
  Future<void> addProduct(String name, int qty, double retail, double wholesale, {double costPrice = 0}) async {
    await d.insert('products', {'name':name.trim(),'qty':qty,'retail':retail,'wholesale':wholesale,'cost_price':costPrice}, conflictAlgorithm: ConflictAlgorithm.abort);
  }
  Future<void> sale(Map<String,Object?> product, int qty) async {
    final id = product['id'] as int; final available = product['qty'] as int;
    if (qty < 1 || qty > available) throw Exception('الكمية غير متاحة في المخزون');
    final price = (product['retail'] as num).toDouble(); final now = DateTime.now().toIso8601String();
    await d.transaction((t) async {
      await t.update('products', {'qty':available-qty}, where:'id=?', whereArgs:[id]);
      await t.insert('logs', {'kind':'بيع','product':product['name'],'qty':qty,'price':price,'total':price*qty,'created_at':now});
    });
  }
  Future<void> purchase(Map<String,Object?> product, int qty, double retail, double wholesale) async {
    final id = product['id'] as int; final oldQty = product['qty'] as int; final oldR=(product['retail'] as num).toDouble(); final oldW=(product['wholesale'] as num).toDouble(); final now=DateTime.now().toIso8601String();
    await d.transaction((t) async {
      await t.update('products', {'qty':oldQty+qty,'retail':retail,'wholesale':wholesale}, where:'id=?', whereArgs:[id]);
      await t.insert('logs', {'kind':'شراء','product':product['name'],'qty':qty,'price':retail,'total':retail*qty,'created_at':now});
      if (oldR != retail || oldW != wholesale) await t.insert('logs', {'kind':'تعديل سعر','product':product['name'],'qty':0,'price':retail,'old_retail':oldR,'new_retail':retail,'old_wholesale':oldW,'new_wholesale':wholesale,'total':0,'created_at':now});
    });
  }
  Future<int> saveInvoice({required String kind, required List<Map<String, Object?>> items, String saleType = 'قطاعي', String customerName = '', String customerPhone = '', String invoiceName = ''}) async {
    if (items.isEmpty) throw Exception('أضف صنفًا واحدًا على الأقل');
    final now = DateTime.now().toIso8601String();
    return d.transaction((t) async {
      var total = 0.0, costTotal = 0.0;
      final prepared = <Map<String, Object?>>[];
      for (final item in items) {
        final id = item['product_id'] as int;
        final found = await t.query('products', where: 'id=?', whereArgs: [id], limit: 1);
        if (found.isEmpty) throw Exception('أحد الأصناف غير موجود');
        final product = found.first;
        final qty = item['qty'] as int;
        if (qty < 1) throw Exception('الكمية غير صحيحة');
        final unitPrice = (item['unit_price'] as num).toDouble();
        final unitCost = kind == 'بيع' ? (product['cost_price'] as num).toDouble() : (item['unit_cost'] as num).toDouble();
        if (kind == 'بيع' && qty > (product['qty'] as int)) throw Exception('الكمية المطلوبة من ${product['name']} أكبر من المتاح');
        total += qty * unitPrice; costTotal += qty * unitCost;
        prepared.add({'product': product, 'qty': qty, 'unit_price': unitPrice, 'unit_cost': unitCost, 'unit_wholesale': kind == 'بيع' ? (product['wholesale'] as num).toDouble() : 0.0, 'line_total': qty * unitPrice, 'new_retail': item['new_retail'], 'new_wholesale': item['new_wholesale'], 'old_retail': product['retail'], 'old_wholesale': product['wholesale']});
      }
      final invoiceId = await t.insert('invoices', {'kind': kind, 'sale_type': kind == 'بيع' ? saleType : null, 'customer_name': customerName.trim(), 'customer_phone': customerPhone.trim(), 'total': total, 'cost_total': kind == 'بيع' ? costTotal : total, 'created_at': now, 'status': 'active', 'invoice_name': invoiceName.trim()});
      if (kind == 'بيع') {
        await t.insert('cash_movements', {'kind':'داخل','reason':'مبيعات فاتورة رقم $invoiceId','amount':total,'created_at':now});
      }
      for (final row in prepared) {
        final product = row['product'] as Map<String, Object?>; final qty = row['qty'] as int; final id = product['id'] as int;
        final unitPrice = row['unit_price'] as double; final unitCost = row['unit_cost'] as double;
        await t.insert('invoice_items', {'invoice_id': invoiceId, 'product_id': id, 'product_name': product['name'], 'qty': qty, 'unit_price': unitPrice, 'unit_cost': unitCost, 'unit_wholesale': row['unit_wholesale'], 'line_total': row['line_total'], 'old_retail': row['old_retail'], 'old_wholesale': row['old_wholesale'], 'new_retail': row['new_retail'], 'new_wholesale': row['new_wholesale']});
        if (kind == 'بيع') {
          await t.update('products', {'qty': (product['qty'] as int) - qty}, where: 'id=?', whereArgs: [id]);
        } else {
          await t.update('products', {'qty': (product['qty'] as int) + qty, 'cost_price': (((product['qty'] as int) * ((product['cost_price'] as num).toDouble())) + (qty * unitCost)) / ((product['qty'] as int) + qty), 'retail': (row['new_retail'] as num).toDouble(), 'wholesale': (row['new_wholesale'] as num).toDouble()}, where: 'id=?', whereArgs: [id]);
        }
        await t.insert('logs', {'kind': kind, 'product': product['name'], 'qty': qty, 'price': unitPrice, 'total': row['line_total'], 'created_at': now, 'invoice_id': invoiceId});
      }
      return invoiceId;
    });
  }

  Future<void> updateSaleInvoice({required int invoiceId, required List<Map<String, Object?>> items, required String saleType, required String customerName, required String customerPhone, String invoiceName = ''}) async {
    if (items.isEmpty) throw Exception('الفاتورة لازم تحتوي على صنف واحد على الأقل');
    await d.transaction((t) async {
      final headers = await t.query('invoices', where: 'id=?', whereArgs: [invoiceId], limit: 1);
      if (headers.isEmpty || headers.first['kind'] != 'بيع' || headers.first['status'] != 'active') throw Exception('الفاتورة غير موجودة أو لا يمكن تعديلها');
      final oldItems = await t.query('invoice_items', where: 'invoice_id=?', whereArgs: [invoiceId]);
      for (final old in oldItems) { await t.rawUpdate('UPDATE products SET qty=qty+? WHERE id=?', [old['qty'], old['product_id']]); }
      var total = 0.0, costTotal = 0.0; final prepared = <Map<String, Object?>>[];
      for (final item in items) {
        final id = item['product_id'] as int; final found = await t.query('products', where: 'id=?', whereArgs: [id], limit: 1);
        if (found.isEmpty) throw Exception('أحد الأصناف لم يعد موجودًا');
        final product = found.first; final qty = item['qty'] as int; final unit = (item['unit_price'] as num).toDouble();
        if (qty < 1 || qty > (product['qty'] as int)) throw Exception('الكمية المطلوبة من ' + product['name'].toString() + ' أكبر من المتاح');
        final unitCost = (product['cost_price'] as num).toDouble(); final unitWholesale = (product['wholesale'] as num).toDouble(); total += qty * unit; costTotal += qty * unitCost;
        prepared.add({'product': product, 'qty': qty, 'unit_price': unit, 'unit_cost': unitCost, 'unit_wholesale': unitWholesale, 'line_total': qty * unit});
      }
      await t.delete('invoice_items', where: 'invoice_id=?', whereArgs: [invoiceId]); await t.delete('logs', where: 'invoice_id=?', whereArgs: [invoiceId]);
      final now = DateTime.now().toIso8601String();
      for (final row in prepared) { final product = row['product'] as Map<String, Object?>; final qty = row['qty'] as int; final id = product['id'] as int;
        await t.insert('invoice_items', {'invoice_id': invoiceId, 'product_id': id, 'product_name': product['name'], 'qty': qty, 'unit_price': row['unit_price'], 'unit_cost': row['unit_cost'], 'unit_wholesale': row['unit_wholesale'], 'line_total': row['line_total']});
        await t.update('products', {'qty': (product['qty'] as int) - qty}, where: 'id=?', whereArgs: [id]);
        await t.insert('logs', {'kind': 'بيع', 'product': product['name'], 'qty': qty, 'price': row['unit_price'], 'total': row['line_total'], 'created_at': now, 'invoice_id': invoiceId});
      }
      await t.update('invoices', {'sale_type': saleType, 'customer_name': customerName.trim(), 'customer_phone': customerPhone.trim(), 'invoice_name': invoiceName.trim(), 'total': total, 'cost_total': costTotal}, where: 'id=?', whereArgs: [invoiceId]);
      await t.update('cash_movements', {'amount': total}, where: "kind='داخل' AND reason=?", whereArgs: ['مبيعات فاتورة رقم $invoiceId']);
    });
  }

  Future<void> _reversePurchaseItems(Transaction t, List<Map<String, Object?>> oldItems) async {
    for (final old in oldItems) {
      final id = old['product_id'] as int; final found = await t.query('products', where: 'id=?', whereArgs: [id], limit: 1);
      if (found.isEmpty) throw Exception('لا يمكن إلغاء الفاتورة: أحد الأصناف لم يعد موجودًا');
      final product = found.first; final oldQty = old['qty'] as int; final currentQty = product['qty'] as int;
      if (currentQty < oldQty) throw Exception('لا يمكن تعديل أو إلغاء الفاتورة؛ الكمية المتبقية من ' + product['name'].toString() + ' أقل من كمية الفاتورة');
      final currentCost = (product['cost_price'] as num).toDouble(); final purchaseCost = (old['unit_cost'] as num).toDouble();
      final remainingQty = currentQty - oldQty; final remainingValue = currentQty * currentCost - oldQty * purchaseCost;
      if (remainingQty > 0 && remainingValue < -0.01) throw Exception('تعذر إعادة حساب تكلفة ' + product['name'].toString() + ' بأمان؛ راجع تكلفة المخزون يدويًا');
      final values = <String, Object?>{'qty': remainingQty, 'cost_price': remainingQty == 0 ? 0.0 : (remainingValue < 0 ? 0.0 : remainingValue / remainingQty)};
      final nr = old['new_retail']; final nw = old['new_wholesale']; final or = old['old_retail']; final ow = old['old_wholesale'];
      if (nr != null && or != null && ((product['retail'] as num).toDouble() - (nr as num).toDouble()).abs() < 0.0001) values['retail'] = or;
      if (nw != null && ow != null && ((product['wholesale'] as num).toDouble() - (nw as num).toDouble()).abs() < 0.0001) values['wholesale'] = ow;
      await t.update('products', values, where: 'id=?', whereArgs: [id]);
    }
  }

  Future<void> updatePurchaseInvoice({required int invoiceId, required List<Map<String, Object?>> items, String invoiceName = ''}) async {
    if (items.isEmpty) throw Exception('الفاتورة لازم تحتوي على صنف واحد على الأقل');
    await d.transaction((t) async {
      final headers = await t.query('invoices', where: 'id=?', whereArgs: [invoiceId], limit: 1);
      if (headers.isEmpty || headers.first['kind'] != 'شراء' || headers.first['status'] != 'active') throw Exception('فاتورة الشراء غير موجودة أو تم إلغاؤها');
      final oldItems = await t.query('invoice_items', where: 'invoice_id=?', whereArgs: [invoiceId]); await _reversePurchaseItems(t, oldItems);
      final prepared = <Map<String, Object?>>[]; var total = 0.0;
      for (final item in items) {
        final id = item['product_id'] as int; final found = await t.query('products', where: 'id=?', whereArgs: [id], limit: 1);
        if (found.isEmpty) throw Exception('أحد الأصناف لم يعد موجودًا');
        final product = found.first; final qty = item['qty'] as int; final unitCost = (item['unit_cost'] as num).toDouble();
        final retail = (item['new_retail'] as num).toDouble(); final wholesale = (item['new_wholesale'] as num).toDouble();
        if (qty < 1 || unitCost < 0 || retail < 0 || wholesale < 0) throw Exception('راجع الكميات والأسعار');
        total += qty * unitCost; prepared.add({'product': product, 'qty': qty, 'unit_cost': unitCost, 'retail': retail, 'wholesale': wholesale, 'old_retail': product['retail'], 'old_wholesale': product['wholesale']});
      }
      await t.delete('invoice_items', where: 'invoice_id=?', whereArgs: [invoiceId]); await t.delete('logs', where: 'invoice_id=?', whereArgs: [invoiceId]);
      final now = DateTime.now().toIso8601String();
      for (final row in prepared) {
        final product = row['product'] as Map<String, Object?>; final id = product['id'] as int; final qty = row['qty'] as int; final unitCost = row['unit_cost'] as double;
        final oldQty = product['qty'] as int; final oldCost = (product['cost_price'] as num).toDouble();
        await t.update('products', {'qty': oldQty + qty, 'cost_price': ((oldQty * oldCost) + (qty * unitCost)) / (oldQty + qty), 'retail': row['retail'], 'wholesale': row['wholesale']}, where: 'id=?', whereArgs: [id]);
        await t.insert('invoice_items', {'invoice_id': invoiceId, 'product_id': id, 'product_name': product['name'], 'qty': qty, 'unit_price': unitCost, 'unit_cost': unitCost, 'line_total': qty * unitCost, 'old_retail': row['old_retail'], 'old_wholesale': row['old_wholesale'], 'new_retail': row['retail'], 'new_wholesale': row['wholesale']});
        await t.insert('logs', {'kind': 'شراء', 'product': product['name'], 'qty': qty, 'price': unitCost, 'total': qty * unitCost, 'created_at': now, 'invoice_id': invoiceId});
      }
      await t.update('invoices', {'total': total, 'cost_total': total, 'invoice_name': invoiceName.trim()}, where: 'id=?', whereArgs: [invoiceId]);
    });
  }

  Future<void> cancelPurchaseInvoice(int invoiceId) async {
    await d.transaction((t) async {
      final headers = await t.query('invoices', where: 'id=?', whereArgs: [invoiceId], limit: 1);
      if (headers.isEmpty || headers.first['kind'] != 'شراء' || headers.first['status'] != 'active') throw Exception('فاتورة الشراء غير موجودة أو تم إلغاؤها من قبل');
      final oldItems = await t.query('invoice_items', where: 'invoice_id=?', whereArgs: [invoiceId]); await _reversePurchaseItems(t, oldItems);
      await t.update('invoices', {'status': 'cancelled'}, where: 'id=?', whereArgs: [invoiceId]);
      await t.update('logs', {'kind': 'إلغاء شراء'}, where: 'invoice_id=?', whereArgs: [invoiceId]);
    });
  }
  Future<void> createBackup() async {
    final path = await databaseFilePath;
    await d.rawQuery('PRAGMA wal_checkpoint(FULL)');
    await db!.close();
    db = null;
    try {
      final bytes = await File(path).readAsBytes();
      final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
      final saved = await FilePicker.platform.saveFile(
        dialogTitle: 'حفظ نسخة احتياطية من بيانات المحل',
        fileName: 'AlgendyGroup_Backup_$stamp.db',
        type: FileType.custom,
        allowedExtensions: ['db'],
        bytes: bytes,
      );
      if (saved == null) throw Exception('تم إلغاء حفظ النسخة الاحتياطية');
    } finally {
      await init();
    }
  }

  Future<void> restoreBackup() async {
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: 'اختيار النسخة الاحتياطية',
      type: FileType.custom,
      allowedExtensions: ['db'],
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) throw Exception('لم يتم اختيار ملف');
    final selected = picked.files.single;
    final bytes = selected.bytes ?? (selected.path == null ? null : await File(selected.path!).readAsBytes());
    if (bytes == null || bytes.isEmpty) throw Exception('تعذر قراءة ملف النسخة الاحتياطية');

    final directory = await getDatabasesPath();
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final tempPath = p.join(directory, 'restore_check_$stamp.db');
    final livePath = await databaseFilePath;
    final safetyPath = p.join(directory, 'before_restore_$stamp.db');
    final tempFile = File(tempPath);
    await tempFile.writeAsBytes(bytes, flush: true);

    Database? checkDb;
    try {
      checkDb = await openDatabase(tempPath, readOnly: true, singleInstance: false);
      final integrity = await checkDb.rawQuery('PRAGMA integrity_check');
      final result = integrity.isEmpty ? '' : integrity.first.values.first.toString().toLowerCase();
      final tables = await checkDb.rawQuery("SELECT name FROM sqlite_master WHERE type='table' AND name IN ('products','logs','settings')");
      if (result != 'ok' || tables.length != 3) throw Exception('الملف غير صالح أو ليس نسخة احتياطية من التطبيق');
    } finally {
      await checkDb?.close();
    }

    await db!.rawQuery('PRAGMA wal_checkpoint(FULL)');
    await db!.close();
    db = null;
    try {
      await File(livePath).copy(safetyPath);
      await tempFile.copy(livePath);
      await init();
    } catch (_) {
      if (await File(safetyPath).exists()) {
        await File(safetyPath).copy(livePath);
        await init();
      }
      rethrow;
    } finally {
      if (await tempFile.exists()) await tempFile.delete();
      final safety = File(safetyPath);
      if (await safety.exists()) await safety.delete();
    }
  }

  Future<void> addCashMovement(String kind, String reason, double amount) async {
    if (amount <= 0 || reason.trim().isEmpty) throw Exception('اكتب السبب ومبلغًا صحيحًا');
    await d.insert('cash_movements', {'kind': kind, 'reason': reason.trim(), 'amount': amount, 'created_at': DateTime.now().toIso8601String()});
  }

  Future<Map<String, double>> dailySummary(String day) async {
    final sales = await d.query('invoices', where: "kind='بيع' AND status='active' AND substr(created_at,1,10)=?", whereArgs: [day]);
    var retail = 0.0, wholesale = 0.0, revenue = 0.0;
    for (final invoice in sales) { final amount = (invoice['total'] as num).toDouble(); revenue += amount; if (invoice['sale_type'] == 'جملة') wholesale += amount; else retail += amount; }
    final profitRows = await d.rawQuery("SELECT COALESCE(SUM((ii.unit_price-ii.unit_wholesale)*ii.qty),0) AS profit FROM invoice_items ii INNER JOIN invoices i ON i.id=ii.invoice_id WHERE i.kind='بيع' AND i.status='active' AND i.sale_type='قطاعي' AND substr(i.created_at,1,10)=?", [day]);
    final grossProfit = (profitRows.first['profit'] as num).toDouble();
    final expenses = await d.rawQuery("SELECT COALESCE(SUM(amount),0) AS total FROM cash_movements WHERE kind='خارج' AND substr(created_at,1,10)=?", [day]);
    final expenseTotal = (expenses.first['total'] as num).toDouble();
    return {'retail': retail, 'wholesale': wholesale, 'sales': revenue, 'cost': 0.0, 'gross_profit': grossProfit, 'expenses': expenseTotal, 'net_profit': grossProfit - expenseTotal, 'invoice_count': sales.length.toDouble()};
  }

  Future<Map<String, Object?>> inventoryValuation() async {
    final rows = await products(); var wholesale = 0.0, retail = 0.0;
    for (final item in rows) { final qty = item['qty'] as int; wholesale += qty * (item['wholesale'] as num).toDouble(); retail += qty * (item['retail'] as num).toDouble(); }
    return {'items': rows, 'wholesale': wholesale, 'retail': retail};
  }

  Future<List<Map<String, Object?>>> cashMovements({String? day}) async => d.query('cash_movements', where: day == null ? null : 'substr(created_at,1,10)=?', whereArgs: day == null ? null : [day], orderBy: 'id DESC');

  Future<Map<String, double>> cashTotals({String? day}) async {
    final where = day == null ? '' : ' WHERE substr(created_at,1,10)=?'; final args = day == null ? <Object?>[] : <Object?>[day];
    final rows = await d.rawQuery('SELECT kind, COALESCE(SUM(amount),0) AS total FROM cash_movements$where GROUP BY kind', args);
    var incoming = 0.0, outgoing = 0.0; for (final row in rows) { if (row['kind'] == 'داخل') incoming = (row['total'] as num).toDouble(); if (row['kind'] == 'خارج') outgoing = (row['total'] as num).toDouble(); }
    return {'incoming': incoming, 'outgoing': outgoing, 'net': incoming - outgoing};
  }
  Future<List<Map<String, Object?>>> invoiceHistory({String? day}) async => d.query('invoices', where: day == null ? null : 'substr(created_at,1,10)=?', whereArgs: day == null ? null : [day], orderBy: 'id DESC');
  Future<List<Map<String, Object?>>> invoiceItems(int invoiceId) async => d.query('invoice_items', where: 'invoice_id=?', whereArgs: [invoiceId], orderBy: 'id ASC');
  Future<List<Map<String,Object?>>> logs({String? kind, String? day}) async {
    final where=<String>[]; final args=<Object?>[];
    if (kind != null && kind != 'الكل') { where.add('kind=?'); args.add(kind); }
    if (day != null) { where.add("substr(created_at,1,10)=?"); args.add(day); }
    return d.query('logs', where: where.isEmpty ? null : where.join(' AND '), whereArgs: args.isEmpty ? null : args, orderBy:'id DESC');
  }
  Future<String> pin() async { final r=await d.query('settings',where:'k=?',whereArgs:['purchase_pin'],limit:1); return r.isEmpty ? '' : r.first['v'] as String; }
  Future<bool> hasPin() async => (await pin()).isNotEmpty;
  Future<void> changePin(String value) async => d.insert('settings', {'k':'purchase_pin','v':value}, conflictAlgorithm: ConflictAlgorithm.replace);
}


final ValueNotifier<int> syncRevision = ValueNotifier<int>(0);
const _syncVault = FlutterSecureStorage();

class SyncCoordinator with WidgetsBindingObserver {
  SyncCoordinator._();
  static final instance = SyncCoordinator._();
  Timer? _timer;
  bool _running = false;
  bool _started = false;
  String? lastError;

  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(const Duration(seconds: 25), (_) => syncNow());
    syncNow();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) syncNow();
  }

  Future<void> syncNow() async {
    if (_running) return;
    final token = await _syncVault.read(key:'device_token');
    final storeId = await _syncVault.read(key:'store_id');
    final ownDeviceId = await _syncVault.read(key:'device_id');
    if (token == null || storeId == null || ownDeviceId == null) return;
    _running = true;
    var changed = false;
    try {
      String? pushError;
      final pending = await StoreDb.instance.pendingSyncEvents(limit:100);
      for (final event in pending) {
        final eventId = event['event_id'].toString();
        try {
          final payload = jsonDecode(event['payload'].toString());
          final response = await Supabase.instance.client.functions.invoke('api',
            body:{
              'action':'push_event',
              'client_event_id':eventId,
              'entity_type':event['entity_type'],
              'entity_id':event['entity_id'],
              'operation':event['operation'],
              'payload':payload,
            },
            headers:{'x-device-token':token});
          if (response.status < 200 || response.status >= 300) throw Exception(response.data.toString());
          await StoreDb.instance.markSyncEventsSent([eventId]);
        } catch (e) {
          await StoreDb.instance.recordSyncEventFailure(eventId,e.toString());
          pushError ??= 'تعذر رفع بعض التغييرات: $e';
          // Keep this event pending, but do not let one bad/outdated event
          // prevent this device from downloading valid changes from the store.
        }
      }

      final state = await StoreDb.instance.d.query('settings',where:'k=?',whereArgs:['sync_last_seq'],limit:1);
      var cursor = state.isEmpty ? 0 : int.tryParse(state.first['v'].toString()) ?? 0;
      for (var page=0; page<20; page++) {
        final response = await Supabase.instance.client.functions.invoke('api',
          body:{'action':'pull_events','after_seq':cursor,'limit':200},
          headers:{'x-device-token':token});
        if (response.status < 200 || response.status >= 300) throw Exception(response.data.toString());
        final data = Map<String,dynamic>.from(response.data as Map);
        final events = (data['events'] as List? ?? []);
        if (events.isEmpty) break;
        for (final raw in events) {
          final event = Map<String,Object?>.from(raw as Map);
          final seq = int.tryParse(event['server_seq'].toString()) ?? cursor;
          if (event['device_id']?.toString() != ownDeviceId) {
            await StoreDb.instance.applyRemoteSyncEvent(event);
            changed = true;
          }
          if (seq > cursor) cursor = seq;
        }
        await StoreDb.instance.d.insert('settings',{'k':'sync_last_seq','v':cursor.toString()},conflictAlgorithm:ConflictAlgorithm.replace);
        if (events.length < 200) break;
      }
      lastError = pushError;
      if (changed) syncRevision.value++;
    } catch (e) {
      final message = e.toString();
      lastError = message;
      if (message.contains('device_unauthorized') || message.contains('401')) {
        // A revoked device must leave the store and return to the account gate.
        await _syncVault.delete(key:'device_token');
        await _syncVault.delete(key:'device_id');
        await _syncVault.delete(key:'store_id');
        await _syncVault.delete(key:'store_role');
        accountGateRevision.value++;
      }
    } finally {
      _running = false;
    }
  }

  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _started = false;
  }
}

Future<void> _switchStoreDb(String id, bool migrateLocalData) async {
  final keepExistingLocalData = migrateLocalData && StoreDb.instance.activeStoreId == null;
  await StoreDb.instance.switchStore(id, migrateLocalData:keepExistingLocalData);
  await SyncCoordinator.instance.syncNow();
}

class StoreApp extends StatelessWidget {
  const StoreApp({super.key});
  @override Widget build(BuildContext context) => MaterialApp(title:'Algendy Group', debugShowCheckedModeBanner:false, theme:ThemeData(useMaterial3:true, colorScheme:ColorScheme.fromSeed(seedColor:navy), scaffoldBackgroundColor:bg, appBarTheme:const AppBarTheme(backgroundColor:bg, foregroundColor:navy, centerTitle:false), cardTheme:CardThemeData(color:Colors.white,elevation:0,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(18))), inputDecorationTheme:InputDecorationTheme(filled:true,fillColor:Colors.white,border:OutlineInputBorder(borderRadius:BorderRadius.circular(14),borderSide:BorderSide.none),contentPadding:const EdgeInsets.symmetric(horizontal:14,vertical:14))), locale:const Locale('ar'), supportedLocales:const [Locale('ar'),Locale('en')], localizationsDelegates:const [GlobalMaterialLocalizations.delegate,GlobalWidgetsLocalizations.delegate,GlobalCupertinoLocalizations.delegate], home:AccountGate(home:const HomePage(),onStoreReady:_switchStoreDb));
}

class HomePage extends StatefulWidget { const HomePage({super.key}); @override State<HomePage> createState()=>_HomePageState(); }
class _HomePageState extends State<HomePage> {
  int tab=0, productRevision=0, invoiceRevision=0; bool isOwner=false; final titles=['الأصناف','فاتورة بيع','فاتورة شراء','السجل'];
  @override void initState(){super.initState();_loadRole();syncRevision.addListener(_onSynced);}
  Future<void> _loadRole() async {final role=await const FlutterSecureStorage().read(key:'store_role');if(mounted)setState(()=>isOwner=role=='owner');}
  void _onSynced(){if(mounted)setState((){productRevision++;invoiceRevision++;});}
  @override void dispose(){syncRevision.removeListener(_onSynced);super.dispose();}
  @override Widget build(BuildContext context) => Scaffold(appBar:AppBar(title:Text(titles[tab],style:const TextStyle(fontWeight:FontWeight.bold)), actions:[if(tab==0 && isOwner) IconButton(onPressed:()=>showProductDialog(context,refresh),icon:const Icon(Icons.add_circle_outline),tooltip:'إضافة صنف'),if(tab==2) IconButton(onPressed:()=>changePurchasePinDialog(context),icon:const Icon(Icons.password),tooltip:'تغيير كلمة مرور المشتريات'),if(isOwner) IconButton(onPressed:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>const ManagerPage())),icon:const Icon(Icons.manage_accounts_outlined),tooltip:'إدارة المحل'),IconButton(onPressed:() async { await SyncCoordinator.instance.syncNow(); if(context.mounted){ final error=SyncCoordinator.instance.lastError; ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(error==null?'تمت محاولة المزامنة':'تعذر إتمام المزامنة: $error'))); } },icon:const Icon(Icons.sync),tooltip:'مزامنة البيانات')]), body:IndexedStack(index:tab,children:[ProductsPage(key:ValueKey('p$productRevision'),mode:'أصناف'),InvoicePage(key:ValueKey('sale$invoiceRevision'),initialKind:'بيع'),InvoicePage(key:ValueKey('purchase$invoiceRevision'),initialKind:'شراء'),const RecordsPage()]), bottomNavigationBar:NavigationBar(selectedIndex:tab,onDestinationSelected:(v)async{if(v==2&&!await requirePurchaseAccess(context))return;if(mounted)setState((){if(v==0)productRevision++;if(v==1||v==2)invoiceRevision++;tab=v;});},destinations:const [NavigationDestination(icon:Icon(Icons.inventory_2_outlined),selectedIcon:Icon(Icons.inventory_2),label:'الأصناف'),NavigationDestination(icon:Icon(Icons.point_of_sale_outlined),selectedIcon:Icon(Icons.point_of_sale),label:'فاتورة بيع'),NavigationDestination(icon:Icon(Icons.shopping_bag_outlined),selectedIcon:Icon(Icons.shopping_bag),label:'فاتورة شراء'),NavigationDestination(icon:Icon(Icons.history),label:'السجل')]));
  void refresh()=>setState((){productRevision++;invoiceRevision++;});
}

class ProductsPage extends StatefulWidget { final String mode; const ProductsPage({super.key,required this.mode}); @override State<ProductsPage> createState()=>_ProductsPageState(); }
class _ProductsPageState extends State<ProductsPage> {
  final search=TextEditingController(); List<Map<String,Object?>> items=[]; bool loading=true; String? loadError; int _loadRequest=0;
  @override void initState(){super.initState();load();search.addListener(_filterChanged);}
  @override void dispose(){search.dispose();super.dispose();}
  void _filterChanged(){if(mounted)setState((){});}
  Future<void> load() async { final request=++_loadRequest; if(mounted)setState(()=>loading=true); try { final data=List<Map<String,Object?>>.from(await StoreDb.instance.d.rawQuery('SELECT id,name,qty,retail,wholesale,cost_price FROM products ORDER BY name COLLATE NOCASE ASC')); data.sort((a,b)=>compareArabicNames(a['name'] as String,b['name'] as String)); if(!mounted||request!=_loadRequest)return; setState((){items=data;loading=false;loadError=null;}); } catch(e) { if(!mounted||request!=_loadRequest)return; setState((){loading=false;loadError=e.toString();}); } }
  @override
  Widget build(BuildContext context) {
    final isSales = widget.mode == 'مبيعات';
    final isPurch = widget.mode == 'مشتريات';
    final query = _normalizeProductSearch(search.text);
    final visibleItems = query.isEmpty
        ? items
        : items.where((x) => _normalizeProductSearch(x['name'] as String).contains(query)).toList();
    if(loading)return const Center(child:CircularProgressIndicator());
    if(loadError!=null)return Center(child:Padding(padding:const EdgeInsets.all(24),child:Column(mainAxisSize:MainAxisSize.min,children:[const Icon(Icons.error_outline,color:Colors.red,size:42),const SizedBox(height:8),const Text('تعذر تحميل الأصناف'),Text(loadError!,textAlign:TextAlign.center),const SizedBox(height:12),FilledButton.icon(onPressed:load,icon:const Icon(Icons.refresh),label:const Text('إعادة المحاولة'))])));
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: TextField(
          controller: search,
          decoration: InputDecoration(
            hintText: 'ابحث عن اسم الصنف...',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: search.text.isEmpty
                ? null
                : IconButton(
                    onPressed: search.clear,
                    icon: const Icon(Icons.close),
                    tooltip: 'مسح البحث',
                  ),
          ),
        ),
      ),
      if (isSales || isPurch)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            isSales ? 'اختار الصنف لبيع كمية منه' : 'اختار الصنف لشراء كمية وتحديث الأسعار',
            style: TextStyle(color: isSales ? green : orange, fontWeight: FontWeight.w600),
          ),
        ),
      Expanded(
        child: visibleItems.isEmpty
            ? Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.inventory_2_outlined, size: 54, color: Colors.blueGrey.shade200),
                  const SizedBox(height: 12),
                  Text(
                    items.isEmpty ? 'مفيش أصناف لسه. اضغط + لإضافة أول صنف.' : 'مفيش صنف بالاسم ده',
                    style: const TextStyle(color: Colors.blueGrey),
                  ),
                ]),
              )
            : ListView.separated(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                itemCount: visibleItems.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (context, i) {
                  final x = visibleItems[i];
                  final qty = x['qty'] as int;
                  final r = (x['retail'] as num).toDouble();
                  final w = (x['wholesale'] as num).toDouble();
                  return Card(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(18),
                      onTap: () => isSales
                          ? saleDialog(context, x, load)
                          : isPurch
                              ? purchaseDialog(context, x, load)
                              : showProductDialog(context, load, product: x),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Row(children: [
                            Expanded(child: Text(x['name'] as String, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17))),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              decoration: BoxDecoration(
                                color: qty <= 3 ? const Color(0xFFFFE9E6) : const Color(0xFFE5F5EC),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text('الكمية: $qty', style: TextStyle(color: qty <= 3 ? Colors.red.shade700 : green, fontWeight: FontWeight.w700)),
                            ),
                          ]),
                          const SizedBox(height: 12),
                          Row(children: [
                            Expanded(child: priceTile('سعر القطاعي', money(r), const Color(0xFF3978C6))),
                            const SizedBox(width: 8),
                            Expanded(child: priceTile('سعر الجملة', money(w), const Color(0xFF8265C7))),
                            const SizedBox(width: 8),
                            Expanded(child: priceTile('إجمالي القطاعي', money(qty * r), green)),
                          ]),
                          if (isSales || isPurch)
                            Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                                Text(isSales ? 'اضغط لتسجيل بيع' : 'اضغط لتسجيل شراء', style: TextStyle(color: isSales ? green : orange, fontWeight: FontWeight.bold)),
                                const SizedBox(width: 5),
                                Icon(Icons.chevron_left, color: isSales ? green : orange),
                              ]),
                            ),
                        ]),
                      ),
                    ),
                  );
                },
              ),
      ),
    ]);
  }
}
String _normalizeProductSearch(String value){return value.toLowerCase().replaceAll(RegExp(r'[ًٌٍَُِّْـ]'),'').replaceAll('أ','ا').replaceAll('إ','ا').replaceAll('آ','ا').replaceAll('ى','ي').replaceAll('ة','ه').replaceAll(RegExp(r'\s+'),' ').trim();}
Widget priceTile(String label,String value,Color c)=>Container(padding:const EdgeInsets.all(9),decoration:BoxDecoration(color:c.withOpacity(.08),borderRadius:BorderRadius.circular(12)),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(label,style:const TextStyle(fontSize:10,color:Colors.black54)),const SizedBox(height:4),FittedBox(fit:BoxFit.scaleDown,alignment:Alignment.centerRight,child:Text(value,style:TextStyle(color:c,fontWeight:FontWeight.bold,fontSize:12)))]));

Future<void> showProductDialog(BuildContext context,VoidCallback refresh,{Map<String,Object?>? product}) async {
  final role = await const FlutterSecureStorage().read(key:'store_role');
  if (role == 'worker') { snack(context,'إضافة الأصناف وتعديل بياناتها متاحان لمدير المحل فقط'); return; } final name=TextEditingController(text:product?['name'] as String? ?? ''); final qty=TextEditingController(text:product?['qty'].toString() ?? '0'); final retail=TextEditingController(text:product?['retail'].toString() ?? '0'); final wholesale=TextEditingController(text:product?['wholesale'].toString() ?? '0'); final cost=TextEditingController(text:product?['cost_price']?.toString() ?? '0'); final form=GlobalKey<FormState>(); final result=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:Text(product==null?'إضافة صنف جديد':'تعديل بيانات الصنف'),content:Form(key:form,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[field(name,'اسم الصنف'),field(qty,'الكمية',numeric:true),field(retail,'سعر القطاعي',numeric:true),field(wholesale,'سعر الجملة',numeric:true),field(cost,'تكلفة الشراء للوحدة',numeric:true)]))),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('إلغاء')),FilledButton(onPressed:(){if(form.currentState!.validate())Navigator.pop(ctx,true);},child:const Text('حفظ'))])); if(result!=true)return; try {if(product==null){await StoreDb.instance.addProduct(name.text,int.parse(qty.text),double.parse(retail.text),double.parse(wholesale.text),costPrice:double.parse(cost.text));}else{if(!await requirePurchaseAccess(context))return; final oldR=(product['retail'] as num).toDouble(); final newR=double.parse(retail.text); final oldW=(product['wholesale'] as num).toDouble(); final newW=double.parse(wholesale.text); await StoreDb.instance.d.update('products',{'qty':int.parse(qty.text),'retail':newR,'wholesale':newW,'cost_price':double.parse(cost.text)},where:'id=?',whereArgs:[product['id']]); if(oldR!=newR||oldW!=newW)await StoreDb.instance.d.insert('logs',{'kind':'تعديل سعر','product':name.text,'qty':0,'price':newR,'old_retail':oldR,'new_retail':newR,'old_wholesale':oldW,'new_wholesale':newW,'total':0,'created_at':DateTime.now().toIso8601String()});} refresh(); if(context.mounted)snack(context,'تم الحفظ بنجاح');}catch(e){if(context.mounted)snack(context,e.toString().contains('UNIQUE')?'اسم الصنف موجود بالفعل':'حصل خطأ أثناء الحفظ');}}
Widget field(TextEditingController c,String label,{bool numeric=false})=>Padding(padding:const EdgeInsets.only(bottom:10),child:TextFormField(controller:c,keyboardType:numeric?const TextInputType.numberWithOptions(decimal:true):TextInputType.text,validator:(v){if(v==null||v.trim().isEmpty)return'اكتب $label';if(numeric&&(double.tryParse(v)==null||double.parse(v)<0))return'اكتب رقم صحيح';return null;},decoration:InputDecoration(labelText:label)));

Future<void> saleDialog(BuildContext context,Map<String,Object?> product,VoidCallback refresh) async {final q=TextEditingController(text:'1');final form=GlobalKey<FormState>();final n=await showDialog<int>(context:context,builder:(ctx)=>AlertDialog(title:Text('بيع ${product['name']}'),content:Form(key:form,child:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.start,children:[Text('المتاح في المخزن: ${product['qty']}'),const SizedBox(height:12),TextFormField(controller:q,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'الكمية المباعة'),validator:(v){final a=int.tryParse(v??'');if(a==null||a<1)return'اكتب كمية صحيحة';if(a>(product['qty'] as int))return'الكمية أكبر من المتاح';return null;})])),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إلغاء')),FilledButton(onPressed:(){if(form.currentState!.validate())Navigator.pop(ctx,int.parse(q.text));},child:const Text('حفظ البيع'))]));if(n==null)return;try{await StoreDb.instance.sale(product,n);refresh();if(context.mounted)snack(context,'تم تسجيل البيع وتحديث المخزون');}catch(e){if(context.mounted)snack(context,e.toString());}}

Future<void> purchaseDialog(BuildContext context,Map<String,Object?> product,VoidCallback refresh) async {if(!await requirePurchaseAccess(context))return;final q=TextEditingController(text:'1');final r=TextEditingController(text:product['retail'].toString());final w=TextEditingController(text:product['wholesale'].toString());final form=GlobalKey<FormState>();final values=await showDialog<List<double>>(context:context,builder:(ctx)=>AlertDialog(title:Text('شراء ${product['name']}'),content:Form(key:form,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[Text('الكمية الحالية: ${product['qty']}',style:const TextStyle(color:Colors.blueGrey)),field(q,'الكمية المشتراة',numeric:true),field(r,'سعر القطاعي الجديد',numeric:true),field(w,'سعر الجملة الجديد',numeric:true)]))),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إلغاء')),FilledButton(onPressed:(){if(form.currentState!.validate()&&int.parse(q.text)>0)Navigator.pop(ctx,[int.parse(q.text).toDouble(),double.parse(r.text),double.parse(w.text)]);},child:const Text('حفظ الشراء'))]));if(values==null)return;try{await StoreDb.instance.purchase(product,values[0].toInt(),values[1],values[2]);refresh();if(context.mounted)snack(context,'تم تسجيل الشراء وتحديث المخزون');}catch(e){if(context.mounted)snack(context,'حصل خطأ أثناء الحفظ');}}

Future<bool> requirePurchaseAccess(BuildContext context) async {
  final role = await const FlutterSecureStorage().read(key: 'store_role');
  if (role == 'worker') { if (context.mounted) snack(context, 'الصلاحية دي متاحة لمدير المحل فقط'); return false; }
  final saved = await StoreDb.instance.pin();
  if (saved.isEmpty) {
    final next = TextEditingController();
    final confirm = TextEditingController();
    final ok = await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:const Text('إنشاء باسورد المشتريات'),content:Column(mainAxisSize:MainAxisSize.min,children:[TextField(controller:next,obscureText:true,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'اكتب باسورد جديد (4 أرقام على الأقل)')),const SizedBox(height:8),TextField(controller:confirm,obscureText:true,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'أكد الباسورد'))]),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('إلغاء')),FilledButton(onPressed:()=>Navigator.pop(ctx,next.text.trim().length>=4&&next.text.trim()==confirm.text.trim()),child:const Text('حفظ'))]));
    if(ok==true){await StoreDb.instance.changePin(next.text.trim());next.dispose();confirm.dispose();return true;}
    next.dispose();confirm.dispose();
    if(context.mounted)snack(context,'الباسورد غير متطابق أو أقل من 4 أرقام');
    return false;
  }
  final entered=await askPin(context);
  if(entered==null)return false;
  if(entered!=saved){if(context.mounted)snack(context,'باسورد صاحب المحل غير صحيح');return false;}
  return true;
}
Future<String?> askPin(BuildContext context) async {final c=TextEditingController();return showDialog<String>(context:context,builder:(ctx)=>AlertDialog(title:const Text('إدخال باسورد المشتريات'),content:TextField(controller:c,obscureText:true,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'الباسورد')),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إلغاء')),FilledButton(onPressed:()=>Navigator.pop(ctx,c.text),child:const Text('تأكيد'))]));}
void snack(BuildContext context,String s)=>ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(s),behavior:SnackBarBehavior.floating));
Future<void> changePurchasePinDialog(BuildContext context) async {
  final saved=await StoreDb.instance.pin();
  if(saved.isNotEmpty){final current=await askPin(context); if(current==null)return;
    if(current!=saved){if(context.mounted)snack(context,'كلمة المرور الحالية غير صحيحة');return;}}
  final next=TextEditingController();
  final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:const Text('تغيير كلمة مرور المشتريات'),content:TextField(controller:next,obscureText:true,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'كلمة المرور الجديدة (4 أرقام على الأقل)')),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('إلغاء')),FilledButton(onPressed:()=>Navigator.pop(ctx,next.text.trim().length>=4),child:const Text('حفظ'))]));
  if(ok==true){await StoreDb.instance.changePin(next.text.trim());if(context.mounted)snack(context,'تم تغيير كلمة مرور المشتريات');}
  next.dispose();
}


class InvoicePage extends StatefulWidget { final String initialKind; final int? editInvoiceId; const InvoicePage({super.key,this.initialKind='بيع',this.editInvoiceId}); @override State<InvoicePage> createState()=>_InvoicePageState(); }
class _InvoicePageState extends State<InvoicePage> {
  String kind='بيع', saleType='قطاعي'; List<Map<String,Object?>> products=[]; final List<Map<String,Object?>> cart=[]; int? selectedId; bool loading=true, editLoaded=false;
  final productSearch=TextEditingController();
  final qty=TextEditingController(text:'1'), price=TextEditingController(), cost=TextEditingController(), retail=TextEditingController(), wholesale=TextEditingController(), customer=TextEditingController(), phone=TextEditingController(), invoiceName=TextEditingController();
  @override void initState(){super.initState();kind=widget.initialKind;loadProducts();}
  @override void dispose(){qty.dispose();price.dispose();cost.dispose();retail.dispose();wholesale.dispose();customer.dispose();phone.dispose();invoiceName.dispose();productSearch.dispose();super.dispose();}
  Future<void> loadProducts() async { try { final p=List<Map<String,Object?>>.from(await StoreDb.instance.d.rawQuery('SELECT id,name,qty,retail,wholesale,cost_price FROM products ORDER BY name COLLATE NOCASE ASC')); p.sort((a,b)=>compareArabicNames(a['name'] as String,b['name'] as String)); if(!mounted)return; setState((){products=p;loading=false;if(p.isNotEmpty){selectedId??=p.first['id'] as int;syncFields();}}); if(widget.editInvoiceId!=null&&!editLoaded)await loadExisting(); } catch(e) { if(mounted)setState(()=>loading=false); } }
  Future<void> loadExisting() async {final id=widget.editInvoiceId!;final headers=await StoreDb.instance.d.query('invoices',where:'id=?',whereArgs:[id],limit:1);if(headers.isEmpty)return;final h=headers.first;final lines=await StoreDb.instance.invoiceItems(id);if(!mounted)return;setState((){editLoaded=true;saleType=(h['sale_type'] as String?)??'قطاعي';customer.text=(h['customer_name'] as String?)??'';phone.text=(h['customer_phone'] as String?)??'';invoiceName.text=(h['invoice_name'] as String?)??'';for(final line in lines){Map<String,Object?>? p;for(final candidate in products){if(candidate['id']==line['product_id']){p=candidate;break;}}if(p!=null){cart.add({'product_id':p['id'],'name':line['product_name'],'qty':line['qty'],'unit_price':(line['unit_price'] as num).toDouble(),'unit_cost':(line['unit_cost'] as num).toDouble(),'new_retail':p['retail'],'new_wholesale':p['wholesale']});}}});}
  Map<String,Object?>? get selected { for(final p in products){if(p['id']==selectedId)return p;} return null; }
  void syncFields(){final p=selected;if(p==null)return;price.text=kind=='بيع'?((saleType=='جملة'?p['wholesale']:p['retail']) as num).toString():((p['cost_price'] as num?)??0).toString();cost.text=((p['cost_price'] as num?)??0).toString();retail.text=p['retail'].toString();wholesale.text=p['wholesale'].toString();}
  double get total=>cart.fold(0.0,(s,x)=>s+(x['qty'] as int)*(x['unit_price'] as double));
  Future<void> addLine() async { final p=selected; if(p==null)return; final q=int.tryParse(qty.text)??0; final unit=double.tryParse(price.text)??-1; final unitCost=kind=='بيع'?(double.tryParse(cost.text)??0):unit; final newRetail=double.tryParse(retail.text); final newWholesale=double.tryParse(wholesale.text); if(q<1||unit<0||unitCost<0||(kind=='شراء'&&(newRetail==null||newWholesale==null||newRetail<0||newWholesale<0))){snack(context,'راجع الكمية والأسعار');return;} if(kind=='بيع'&&q>(p['qty'] as int)){snack(context,'الكمية أكبر من المتاح');return;} if(cart.any((x)=>x['product_id']==selectedId)){snack(context,'الصنف مضاف بالفعل؛ احذف السطر وعدّله');return;} setState(()=>cart.add({'product_id':selectedId,'name':p['name'],'qty':q,'unit_price':unit,'unit_cost':unitCost,'new_retail':newRetail??0,'new_wholesale':newWholesale??0})); qty.text='1'; }
  Future<void> editProductPrices() async {
    final searchController=TextEditingController();
    final retailController=TextEditingController();
    final wholesaleController=TextEditingController();
    int? editId=selectedId;
    final all=List<Map<String,Object?>>.from(products);
    if(editId!=null){final p=all.firstWhere((x)=>x['id']==editId);retailController.text=p['retail'].toString();wholesaleController.text=p['wholesale'].toString();}
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,setDialogState){
      final q=_normalizeProductSearch(searchController.text);
      final matches=all.where((x)=>_normalizeProductSearch(x['name'] as String).contains(q)).toList();
      if(editId==null&&matches.isNotEmpty){editId=matches.first['id'] as int;retailController.text=matches.first['retail'].toString();wholesaleController.text=matches.first['wholesale'].toString();}
      final selectedMatches=all.where((x)=>x['id']==editId).toList(); final current=selectedMatches.isEmpty?null:selectedMatches.first;
      return AlertDialog(title:const Text('تعديل أسعار صنف'),content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:searchController,decoration:const InputDecoration(labelText:'ابحث عن الصنف',prefixIcon:Icon(Icons.search)),onChanged:(_){setDialogState((){});}),
        const SizedBox(height:8),
        DropdownButtonFormField<int>(value:current==null?null:editId,decoration:const InputDecoration(labelText:'الصنف'),items:matches.map((x)=>DropdownMenuItem<int>(value:x['id'] as int,child:Text(x['name'] as String))).toList(),onChanged:(v){setDialogState((){editId=v;final p=all.firstWhere((x)=>x['id']==v);retailController.text=p['retail'].toString();wholesaleController.text=p['wholesale'].toString();});}),
        const SizedBox(height:8),field(retailController,'سعر القطاعي الجديد',numeric:true),field(wholesaleController,'سعر الجملة الجديد',numeric:true),
      ])),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('إلغاء')),FilledButton(onPressed:current==null||double.tryParse(retailController.text)==null||double.tryParse(wholesaleController.text)==null?null:()=>Navigator.pop(ctx,true),child:const Text('حفظ الأسعار'))]);
    }));
    if(ok==true&&editId!=null){
      final p=all.firstWhere((x)=>x['id']==editId);final nr=double.parse(retailController.text);final nw=double.parse(wholesaleController.text);
      final oldR=(p['retail'] as num).toDouble();final oldW=(p['wholesale'] as num).toDouble();final now=DateTime.now().toIso8601String();
      await StoreDb.instance.d.transaction((t)async{
        await t.update('products',{'retail':nr,'wholesale':nw},where:'id=?',whereArgs:[editId]);
        if(oldR!=nr||oldW!=nw)await t.insert('logs',{'kind':'تعديل سعر','product':p['name'],'qty':0,'price':nr,'old_retail':oldR,'new_retail':nr,'old_wholesale':oldW,'new_wholesale':nw,'total':0,'created_at':now});
      });
      await loadProducts();
      if(mounted)snack(context,'تم تعديل أسعار الصنف بنجاح');
    }
    searchController.dispose();retailController.dispose();wholesaleController.dispose();
  }
  Future<void> save() async { if(kind=='شراء' && !await requirePurchaseAccess(context))return; if(cart.isEmpty){snack(context,'أضف أصناف الفاتورة أولًا');return;} try {if(widget.editInvoiceId!=null){if(kind=='شراء'){await StoreDb.instance.updatePurchaseInvoice(invoiceId:widget.editInvoiceId!,items:cart,invoiceName:invoiceName.text);}else{await StoreDb.instance.updateSaleInvoice(invoiceId:widget.editInvoiceId!,items:cart,saleType:saleType,customerName:customer.text,customerPhone:phone.text,invoiceName:invoiceName.text);}}else{await StoreDb.instance.saveInvoice(kind:kind,items:cart,saleType:saleType,customerName:customer.text,customerPhone:phone.text,invoiceName:invoiceName.text);}if(!mounted)return;setState(()=>cart.clear());if(widget.editInvoiceId!=null){snack(context,kind=='شراء'?'تم تعديل فاتورة الشراء وتحديث المخزون':'تم تعديل الفاتورة وتحديث المخزون');Navigator.of(context).pop();return;}await loadProducts();if(mounted)snack(context,'تم حفظ الفاتورة وتحديث المخزون');}catch(e){if(mounted)snack(context,e.toString().replaceFirst('Exception: ','') );} }
  @override Widget build(BuildContext context){final q=_normalizeProductSearch(productSearch.text);final filteredProducts=products.where((x)=>_normalizeProductSearch(x['name'] as String).contains(q)).toList();return loading?const Center(child:CircularProgressIndicator()):products.isEmpty?const Center(child:Text('أضف أصنافًا أولًا من قسم الأصناف')):Column(children:[Padding(padding:const EdgeInsets.all(12),child:Column(children:[Align(alignment:Alignment.centerRight,child:Text(kind=='بيع'?'فاتورة بيع متعددة الأصناف':'فاتورة شراء متعددة الأصناف',style:const TextStyle(fontWeight:FontWeight.bold,color:navy))),if(kind=='بيع')Row(children:[const Text('نوع البيع:'),const SizedBox(width:10),ChoiceChip(label:const Text('قطاعي'),selected:saleType=='قطاعي',onSelected:(_){setState((){saleType='قطاعي';syncFields();});}),const SizedBox(width:8),ChoiceChip(label:const Text('جملة'),selected:saleType=='جملة',onSelected:(_){setState((){saleType='جملة';syncFields();});})]),if(kind=='شراء')Align(alignment:Alignment.centerLeft,child:TextButton.icon(onPressed:editProductPrices,icon:const Icon(Icons.price_change),label:const Text('تعديل أسعار صنف'))),TextField(controller:productSearch,decoration:InputDecoration(labelText:'ابحث عن صنف في الفاتورة',prefixIcon:const Icon(Icons.search),suffixIcon:productSearch.text.isEmpty?null:IconButton(onPressed:productSearch.clear,icon:const Icon(Icons.close))),onChanged:(_){setState((){});}),const SizedBox(height:6),DropdownButtonFormField<int>(value:filteredProducts.any((x)=>x['id']==selectedId)?selectedId:null,decoration:const InputDecoration(labelText:'اختيار الصنف'),items:filteredProducts.map((x)=>DropdownMenuItem<int>(value:x['id'] as int,child:Text('${x['name']} — المتاح ${x['qty']}'))).toList(),onChanged:(v){setState(()=>selectedId=v);syncFields();},hint:const Text('اختار الصنف من نتائج البحث')),const SizedBox(height:8),Row(children:[Expanded(child:field(qty,'الكمية',numeric:true)),const SizedBox(width:8),Expanded(child:field(price,kind=='بيع'?'سعر البيع للوحدة':'تكلفة الشراء للوحدة',numeric:true))]),if(kind=='شراء')... [Row(children:[Expanded(child:field(retail,'سعر القطاعي الجديد',numeric:true)),const SizedBox(width:8),Expanded(child:field(wholesale,'سعر الجملة الجديد',numeric:true))])],if(kind=='بيع')... [field(customer,'اسم المشتري'),field(phone,'رقم هاتف المشتري')],field(invoiceName,'اسم الفاتورة أو وصفها (اختياري)'),SizedBox(width:double.infinity,child:OutlinedButton.icon(onPressed:addLine,icon:const Icon(Icons.add),label:const Text('إضافة الصنف للفاتورة')))])),Expanded(child:cart.isEmpty?const Center(child:Text('الفاتورة فارغة — أضف أول صنف')):ListView.builder(itemCount:cart.length,itemBuilder:(context,i){final x=cart[i];return Card(child:ListTile(title:Text(x['name'] as String),subtitle:Text('${x['qty']} × ${money(x['unit_price'] as double)}'),trailing:Row(mainAxisSize:MainAxisSize.min,children:[Text(money((x['qty'] as int)*(x['unit_price'] as double))),IconButton(onPressed:()=>setState(()=>cart.removeAt(i)),icon:const Icon(Icons.delete_outline))])));})),SafeArea(child:Container(padding:const EdgeInsets.all(12),decoration:const BoxDecoration(color:Colors.white),child:Row(children:[Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,mainAxisSize:MainAxisSize.min,children:[const Text('إجمالي الفاتورة'),Text(money(total),style:const TextStyle(fontSize:19,fontWeight:FontWeight.bold,color:navy))])),FilledButton.icon(onPressed:save,icon:const Icon(Icons.save),label:Text(widget.editInvoiceId!=null?'حفظ التعديلات':kind=='بيع'?'حفظ فاتورة البيع':'حفظ فاتورة الشراء'))])))]);}
}

class InventoryPage extends StatefulWidget {const InventoryPage({super.key});@override State<InventoryPage> createState()=>_InventoryPageState();}
class _InventoryPageState extends State<InventoryPage>{
  Map<String,Object?>? data; final search=TextEditingController();
  Future<void> load()async{final x=await StoreDb.instance.inventoryValuation();if(mounted)setState(()=>data=x);}
  @override void initState(){super.initState();load();search.addListener(_changed);}
  void _changed(){if(mounted)setState((){});}
  @override void dispose(){search.dispose();super.dispose();}
  @override Widget build(BuildContext context){final rows=(data?['items'] as List<Map<String,Object?>>?)??[];final q=_normalizeProductSearch(search.text);final filtered=rows.where((x)=>_normalizeProductSearch(x['name'] as String).contains(q)).toList();return data==null?const Center(child:CircularProgressIndicator()):Column(children:[Padding(padding:const EdgeInsets.all(12),child:Column(children:[Row(children:[Expanded(child:priceTile('قيمة المخزون بالجملة',money(data!['wholesale'] as double),const Color(0xFF8265C7))),const SizedBox(width:8),Expanded(child:priceTile('قيمة المخزون بالقطاعي',money(data!['retail'] as double),green))]),const SizedBox(height:10),TextField(controller:search,decoration:InputDecoration(labelText:'ابحث عن صنف في الجرد',prefixIcon:const Icon(Icons.search),suffixIcon:search.text.isEmpty?null:IconButton(onPressed:search.clear,icon:const Icon(Icons.close))))])),Expanded(child:filtered.isEmpty?Center(child:Text(rows.isEmpty?'لا توجد أصناف':'لا توجد نتائج للبحث')):ListView.builder(itemCount:filtered.length,itemBuilder:(context,i){final x=filtered[i];final qty=x['qty'] as int;return Card(child:ListTile(title:Text(x['name'] as String),subtitle:Text('الكمية: $qty'),trailing:Column(mainAxisAlignment:MainAxisAlignment.center,crossAxisAlignment:CrossAxisAlignment.end,children:[Text(money(qty*(x['wholesale'] as num).toDouble())),Text(money(qty*(x['retail'] as num).toDouble()),style:const TextStyle(color:green))])));} ))]);}}

class CashPage extends StatefulWidget {const CashPage({super.key});@override State<CashPage> createState()=>_CashPageState();}
class _CashPageState extends State<CashPage> {
  List<Map<String,Object?>> rows=[]; Map<String,double> totals={};
  @override void initState(){super.initState();load();}
  Future<void> load() async { final r=await StoreDb.instance.cashMovements(); final t=await StoreDb.instance.cashTotals(); if(mounted)setState((){rows=r;totals=t;}); }
  Future<void> add(String kind) async {
    final reason=TextEditingController(); final amount=TextEditingController(); final form=GlobalKey<FormState>();
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:Text(kind=='داخل'?'تسجيل مبلغ داخل':'تسجيل مصروف'),content:Form(key:form,child:Column(mainAxisSize:MainAxisSize.min,children:[field(reason,'السبب أو البيان'),field(amount,'المبلغ بالجنيه',numeric:true)])),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('إلغاء')),FilledButton(onPressed:(){if(form.currentState!.validate()&&(double.tryParse(amount.text)??0)>0)Navigator.pop(ctx,true);},child:const Text('حفظ'))]));
    if(ok==true){try{await StoreDb.instance.addCashMovement(kind,reason.text,double.parse(amount.text));await load();}catch(e){if(mounted)snack(context,e.toString());}}
    reason.dispose(); amount.dispose();
  }
  @override Widget build(BuildContext context) {
    return Column(children:[Padding(padding:const EdgeInsets.all(12),child:Column(children:[
      Row(children:[Expanded(child:priceTile('مبالغ داخلة',money(totals['incoming']??0),green)),const SizedBox(width:8),Expanded(child:priceTile('مبالغ خارجة',money(totals['outgoing']??0),orange))]),
      const SizedBox(height:8),priceTile('صافي الحركات المسجلة',money(totals['net']??0),navy),
      const Text('مبيعات فواتير البيع تُسجل تلقائيًا ضمن المبالغ الداخلة، والمصروفات تُسجل يدويًا.',style:TextStyle(fontSize:11,color:Colors.blueGrey)),
      const SizedBox(height:8),
      SizedBox(width:double.infinity,child:FilledButton.tonalIcon(onPressed:()=>add('خارج'),icon:const Icon(Icons.remove),label:const Text('مصروف / خارج'))),
    ])),
    Expanded(child:rows.isEmpty?const Center(child:Text('لا توجد حركات نقدية')):ListView.builder(itemCount:rows.length,itemBuilder:(context,i){final x=rows[i];final incoming=x['kind']=='داخل';return Card(child:ListTile(leading:Icon(incoming?Icons.south_west:Icons.north_east,color:incoming?green:orange),title:Text(x['reason'] as String),subtitle:Text(dateTime(x['created_at'] as String)),trailing:Text(money((x['amount'] as num).toDouble()),style:TextStyle(fontWeight:FontWeight.bold,color:incoming?green:orange))));})),
    ]);
  }
}
class InvoiceHistoryPage extends StatefulWidget {const InvoiceHistoryPage({super.key});@override State<InvoiceHistoryPage> createState()=>_InvoiceHistoryPageState();}
class _InvoiceHistoryPageState extends State<InvoiceHistoryPage> {
  List<Map<String,Object?>> rows=[]; bool loading=true;
  @override void initState(){super.initState();load();}
  Future<void> load() async {final x=await StoreDb.instance.invoiceHistory();if(mounted)setState((){rows=x;loading=false;});}
  Future<void> details(Map<String,Object?> invoice) async {
    final items=await StoreDb.instance.invoiceItems(invoice['id'] as int); if(!mounted)return;
    await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(
      title:Text((invoice['invoice_name'] as String? ?? '').trim().isNotEmpty?(invoice['invoice_name'] as String):'${invoice['kind']=='بيع'?'فاتورة بيع':'فاتورة شراء'} رقم ${invoice['id']}'),
      content:SizedBox(width:360,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.start,children:[
        if((invoice['customer_name'] as String).isNotEmpty)Text('المشتري: ${invoice['customer_name']}'),
        if((invoice['customer_phone'] as String).isNotEmpty)Text('الهاتف: ${invoice['customer_phone']}'),
        Text('التاريخ: ${dateTime(invoice['created_at'] as String)}'),if(invoice['status']=='cancelled')const Text('حالة الفاتورة: ملغاة',style:TextStyle(color:Colors.red,fontWeight:FontWeight.bold)),const Divider(),
        ...items.map((x)=>Padding(padding:const EdgeInsets.symmetric(vertical:4),child:Text('${x['product_name']} — ${x['qty']} × ${money((x['unit_price'] as num).toDouble())} = ${money((x['line_total'] as num).toDouble())}'))),
        const Divider(),Text('الإجمالي: ${money((invoice['total'] as num).toDouble())}',style:const TextStyle(fontWeight:FontWeight.bold)),
      ]))),
      actions:[
        if(invoice['status']!='cancelled' && invoice['kind']=='بيع')TextButton(onPressed:(){Navigator.pop(ctx);Navigator.push(context,MaterialPageRoute(builder:(_)=>Scaffold(appBar:AppBar(title:Text('تعديل فاتورة البيع #${invoice['id']}')),body:InvoicePage(initialKind:'بيع',editInvoiceId:invoice['id'] as int)))).then((_)=>load());},child:const Text('تعديل الفاتورة')),
        if(invoice['status']!='cancelled' && invoice['kind']=='شراء')TextButton(onPressed:()async{
          if(!await requirePurchaseAccess(context))return;
          if(!context.mounted)return;Navigator.pop(ctx);
          Navigator.push(context,MaterialPageRoute(builder:(_)=>Scaffold(appBar:AppBar(title:Text('تعديل فاتورة الشراء #${invoice['id']}')),body:InvoicePage(initialKind:'شراء',editInvoiceId:invoice['id'] as int)))).then((_)=>load());
        },child:const Text('تعديل الفاتورة')),
        if(invoice['status']!='cancelled' && invoice['kind']=='شراء')TextButton(onPressed:()async{
          if(!await requirePurchaseAccess(context))return;
          if(!context.mounted)return;
          final confirm=await showDialog<bool>(context:context,builder:(confirmCtx)=>AlertDialog(title:const Text('إلغاء فاتورة الشراء'),content:const Text('سيتم خصم كميات الفاتورة من المخزون وإلغاء تسجيلها. هل تريد المتابعة؟'),actions:[TextButton(onPressed:()=>Navigator.pop(confirmCtx,false),child:const Text('رجوع')),FilledButton(onPressed:()=>Navigator.pop(confirmCtx,true),child:const Text('تأكيد الإلغاء'))]));
          if(confirm!=true)return;
          try{await StoreDb.instance.cancelPurchaseInvoice(invoice['id'] as int);if(!context.mounted)return;Navigator.pop(ctx);await load();if(context.mounted)snack(context,'تم إلغاء فاتورة الشراء وتحديث المخزون');}catch(e){if(context.mounted)snack(context,e.toString().replaceFirst('Exception: ',' '));}
        },child:const Text('إلغاء الفاتورة')),
        TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('إغلاق')),
      ],
    ));
  }
  @override Widget build(BuildContext context) {
    if(loading)return const Center(child:CircularProgressIndicator());
    if(rows.isEmpty)return const Center(child:Text('لا توجد فواتير محفوظة'));
    return RefreshIndicator(onRefresh:load,child:ListView.builder(padding:const EdgeInsets.all(12),itemCount:rows.length,itemBuilder:(context,i){
      final x=rows[i];final sale=x['kind']=='بيع';
      return Card(child:ListTile(onTap:()=>details(x),leading:CircleAvatar(backgroundColor:(sale?green:orange).withOpacity(.12),child:Icon(sale?Icons.point_of_sale:Icons.shopping_bag,color:sale?green:orange)),title:Text('${(x['invoice_name'] as String? ?? '').trim().isNotEmpty?x['invoice_name']:'${sale?'بيع':'شراء'} — فاتورة #${x['id']}'}${x['status']=='cancelled'?' • ملغاة':''}'),subtitle:Text('${dateTime(x['created_at'] as String)}${(x['customer_name'] as String).isEmpty?'':' • ${x['customer_name']}'}'),trailing:Text(money((x['total'] as num).toDouble()),style:const TextStyle(fontWeight:FontWeight.bold))));
    }));
  }
}
class BackupPage extends StatefulWidget {
  const BackupPage({super.key});
  @override State<BackupPage> createState() => _BackupPageState();
}
class _BackupPageState extends State<BackupPage> {
  bool busy = false;
  Future<bool> ownerAccess() async => requirePurchaseAccess(context);
  Future<void> backup() async {
    if (!await ownerAccess()) return;
    setState(() => busy = true);
    try {
      await StoreDb.instance.createBackup();
      if (mounted) snack(context, 'تم حفظ النسخة الاحتياطية بنجاح');
    } catch (e) {
      if (mounted && !e.toString().contains('إلغاء')) snack(context, e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }
  Future<void> restore() async {
    if (!await ownerAccess()) return;
    final confirm = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('استعادة نسخة احتياطية'),
      content: const Text('الاستعادة هتستبدل بيانات المحل الحالية بالبيانات الموجودة في النسخة المختارة. يفضّل تعمل نسخة احتياطية من البيانات الحالية الأول.'),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('رجوع')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('متابعة'))],
    ));
    if (confirm != true) return;
    setState(() => busy = true);
    try {
      await StoreDb.instance.restoreBackup();
      if (!mounted) return;
      snack(context, 'تمت استعادة البيانات بنجاح');
      Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const HomePage()), (route) => false);
    } catch (e) {
      if (mounted && !e.toString().contains('لم يتم اختيار')) snack(context, e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }
  @override Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(16), children: [
    const Icon(Icons.storage_outlined, size: 54, color: navy),
    const SizedBox(height: 12),
    const Text('حافظ على بيانات المحل', textAlign: TextAlign.center, style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: navy)),
    const SizedBox(height: 8),
    const Text('اعمل نسخة احتياطية واحفظها في مكان آمن، أو استعد بياناتك من ملف نسخة سابقة. النسخة تشمل الأصناف والفواتير والسجل والمصاريف والإعدادات.', textAlign: TextAlign.center),
    const SizedBox(height: 18),
    FilledButton.icon(onPressed: busy ? null : backup, icon: const Icon(Icons.backup_outlined), label: const Text('إنشاء نسخة احتياطية')),
    const SizedBox(height: 10),
    OutlinedButton.icon(onPressed: busy ? null : restore, icon: const Icon(Icons.settings_backup_restore), label: const Text('استعادة نسخة احتياطية')),
    if (busy) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
    const SizedBox(height: 12),
    const Text('مهم: الاستعادة تستبدل البيانات الموجودة حاليًا. احتفظ بنسخة من البيانات الحالية قبل الاستعادة، ولا تشارك ملف النسخة مع أشخاص غير موثوقين.', style: TextStyle(fontSize: 12, color: Colors.blueGrey)),
  ]);
}

class RecordsPage extends StatelessWidget {const RecordsPage({super.key});@override Widget build(BuildContext context)=>DefaultTabController(length:5,child:Column(children:[const TabBar(isScrollable:true,tabs:[Tab(text:'العمليات'),Tab(text:'الفواتير'),Tab(text:'الجرد الكامل'),Tab(text:'المصاريف'),Tab(text:'النسخ الاحتياطي')]),Expanded(child:TabBarView(children:[LogPage(),InvoiceHistoryPage(),InventoryPage(),CashPage(),BackupPage()]))]));}
class LogPage extends StatefulWidget {const LogPage({super.key});@override State<LogPage> createState()=>_LogPageState();}
class _LogPageState extends State<LogPage> {
  String kind='الكل'; DateTime? day; List<Map<String,Object?>> rows=[];
  @override void initState(){super.initState();load();}
  Future<void> load() async {final selectedDay=day==null?null:DateFormat('yyyy-MM-dd').format(day!);final a=await StoreDb.instance.logs(kind:kind,day:selectedDay);if(mounted)setState(()=>rows=a);}
  @override Widget build(BuildContext context) {
    final summaryDay=DateFormat('yyyy-MM-dd').format(day??DateTime.now());
    return Column(children:[
      FutureBuilder<Map<String,double>>(future:StoreDb.instance.dailySummary(summaryDay),builder:(context,s){
        if(!s.hasData)return const SizedBox.shrink();final x=s.data!;
        return Padding(padding:const EdgeInsets.fromLTRB(12,8,12,4),child:Card(child:Padding(padding:const EdgeInsets.all(12),child:Wrap(spacing:14,runSpacing:8,children:[
          const Text('الملخص يحسب فواتير الإصدار الجديد فقط؛ راجع تكلفة الأصناف القديمة قبل الاعتماد على صافي الربح.',style:TextStyle(fontSize:11,color:Colors.blueGrey)),
          Text('قطاعي: ${money(x['retail']??0)}'),Text('جملة: ${money(x['wholesale']??0)}'),Text('المبيعات: ${money(x['sales']??0)}'),
          Text('ربح القطاعي: ${money(x['gross_profit']??0)}'),Text('المصروفات: ${money(x['expenses']??0)}'),Text('الصافي: ${money(x['net_profit']??0)}'),Text('الفواتير: ${(x['invoice_count']??0).toInt()}'),
        ]))));
      }),
      Padding(padding:const EdgeInsets.fromLTRB(14,8,14,12),child:Column(children:[
        DropdownButtonFormField<String>(initialValue:kind,decoration:const InputDecoration(labelText:'نوع العمليات'),items:const ['الكل','بيع','شراء','إلغاء شراء','تعديل سعر'].map((x)=>DropdownMenuItem(value:x,child:Text(x=='الكل'?'كل العمليات':x))).toList(),onChanged:(v){kind=v??'الكل';load();}),
        const SizedBox(height:8),
        Row(children:[Expanded(child:OutlinedButton.icon(onPressed:()async{final chosen=await showDatePicker(context:context,initialDate:day??DateTime.now(),firstDate:DateTime(2020),lastDate:DateTime(2100),locale:const Locale('ar'));if(chosen!=null){day=chosen;load();}},icon:const Icon(Icons.calendar_month),label:Text(day==null?'اختيار يوم':DateFormat('dd/MM/yyyy').format(day!)))),if(day!=null)IconButton(onPressed:(){day=null;load();},icon:const Icon(Icons.close),tooltip:'إلغاء التاريخ')]),
      ])),
      Expanded(child:rows.isEmpty?const Center(child:Text('لا توجد عمليات مسجلة للفترة المختارة',style:TextStyle(color:Colors.blueGrey))):ListView.separated(padding:const EdgeInsets.fromLTRB(12,0,12,16),itemCount:rows.length,separatorBuilder:(_,__)=>const SizedBox(height:8),itemBuilder:(context,i){
        final x=rows[i];final k=x['kind'] as String;final isSale=k=='بيع';final isBuy=k=='شراء';final isCancel=k=='إلغاء شراء';final color=isSale||isCancel?const Color(0xFFD9534F):isBuy?green:const Color(0xFF8265C7);
        final q=x['qty'] as int;final product=x['product'] as String;String detail;
        if(k=='تعديل سعر'){detail='القطاعي: ${money((x['old_retail'] as num?)??0)} ← ${money((x['new_retail'] as num?)??0)}\nالجملة: ${money((x['old_wholesale'] as num?)??0)} ← ${money((x['new_wholesale'] as num?)??0)}';}
        else{detail='${isSale?'تم بيع':isCancel?'تم إلغاء شراء':'تم شراء'} $q من $product\nسعر الوحدة: ${money((x['price'] as num).toDouble())} • الإجمالي: ${money((x['total'] as num).toDouble())}';}
        return Card(child:Padding(padding:const EdgeInsets.all(14),child:Row(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Container(width:42,height:42,decoration:BoxDecoration(color:color.withOpacity(.1),borderRadius:BorderRadius.circular(13)),child:Icon(isSale||isCancel?Icons.remove_shopping_cart:isBuy?Icons.add_shopping_cart:Icons.price_change,color:color)),
          const SizedBox(width:12),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(k=='تعديل سعر'?'تعديل سعر $product':'$k — $product',style:const TextStyle(fontWeight:FontWeight.bold)),const SizedBox(height:5),Text(detail,style:const TextStyle(height:1.5)),const SizedBox(height:6),Text(dateTime(x['created_at'] as String),style:const TextStyle(fontSize:11,color:Colors.blueGrey))])),
        ])));
      })),
    ]);
  }
}