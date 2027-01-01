import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _vault = FlutterSecureStorage();
final ValueNotifier<int> accountGateRevision = ValueNotifier<int>(0);

class AccountGate extends StatefulWidget {
  final Widget home;
  final Future<void> Function(String, bool) onStoreReady;
  const AccountGate({super.key, required this.home, required this.onStoreReady});
  @override State<AccountGate> createState() => _AccountGateState();
}
class _AccountGateState extends State<AccountGate> {
  bool loading = true;
  bool joined = false;
  @override void initState() { super.initState(); accountGateRevision.addListener(_onAccessChanged); check(); }
  void _onAccessChanged() { check(); }
  @override void dispose() { accountGateRevision.removeListener(_onAccessChanged); super.dispose(); }
  Future<void> check() async {
    final token = await _vault.read(key: 'device_token');
    var store = await _vault.read(key: 'store_id');
    if (token != null && token.isNotEmpty && (store == null || store.isEmpty)) {
      try {
        final response = await Supabase.instance.client.functions.invoke('api',body:{'action':'device_status'},headers:{'x-device-token':token});
        if (response.status >= 200 && response.status < 300) {
          final data = Map<String,dynamic>.from(response.data as Map);
          store = data['store_id']?.toString();
          await _vault.write(key:'store_id',value:store);
          await _vault.write(key:'device_id',value:data['device_id']?.toString());
          await _vault.write(key:'store_role',value:data['role']?.toString());
        }
      } catch (_) {}
    }
    if (token != null && token.isNotEmpty && store != null && store.isNotEmpty) await widget.onStoreReady(store, false);
    if (mounted) setState(() { joined = token != null && token.isNotEmpty && store != null && store.isNotEmpty; loading = false; });
  }
  @override Widget build(BuildContext context) {
    if (loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (joined) return widget.home;
    if (Supabase.instance.client.auth.currentSession != null) return CreateStorePage(home: widget.home, onStoreReady: widget.onStoreReady);
    return AccountWelcomePage(home: widget.home, onStoreReady: widget.onStoreReady);
  }
}

class AccountWelcomePage extends StatefulWidget {
  final Widget home;
  final Future<void> Function(String, bool) onStoreReady;
  const AccountWelcomePage({super.key, required this.home, required this.onStoreReady});
  @override State<AccountWelcomePage> createState() => _AccountWelcomePageState();
}
class _AccountWelcomePageState extends State<AccountWelcomePage> {
  final email = TextEditingController();
  final password = TextEditingController();
  bool register = false, busy = false;
  @override void dispose() { email.dispose(); password.dispose(); super.dispose(); }
  Future<void> submit() async {
    if (email.text.trim().isEmpty || password.text.length < 8) { ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('اكتب البريد وكلمة مرور من 8 أحرف على الأقل'))); return; }
    setState(() => busy = true);
    try {
      final auth = Supabase.instance.client.auth;
      if (register) {
        final result = await auth.signUp(email: email.text.trim(), password: password.text, emailRedirectTo: 'io.supabase.algendygroup://login-callback');
        if (result.session == null) {
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تم إنشاء الحساب. أكد البريد الإلكتروني ثم سجل الدخول.')));
        } else if (mounted) Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => CreateStorePage(home: widget.home, onStoreReady: widget.onStoreReady)));
      } else {
        await auth.signInWithPassword(email: email.text.trim(), password: password.text);
        if (mounted) Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => CreateStorePage(home: widget.home, onStoreReady: widget.onStoreReady)));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذر إتمام العملية: ' + e.toString())));
    } finally { if (mounted) setState(() => busy = false); }
  }
  @override Widget build(BuildContext context) => Scaffold(body: SafeArea(child: Center(child: SingleChildScrollView(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [
    const Icon(Icons.storefront, size: 62), const SizedBox(height: 10),
    const Text('Algendy Group', style: TextStyle(fontSize: 25, fontWeight: FontWeight.bold)),
    Text(register ? 'إنشاء حساب مدير جديد' : 'تسجيل دخول المدير'),
    const SizedBox(height: 18),
    TextField(controller: email, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'البريد الإلكتروني')),
    const SizedBox(height: 10),
    TextField(controller: password, obscureText: true, decoration: const InputDecoration(labelText: 'كلمة المرور - 8 أحرف على الأقل')),
    const SizedBox(height: 14),
    SizedBox(width: double.infinity, child: FilledButton(onPressed: busy ? null : submit, child: busy ? const CircularProgressIndicator() : Text(register ? 'إنشاء الحساب' : 'دخول'))),
    TextButton(onPressed: busy ? null : () => setState(() => register = !register), child: Text(register ? 'لديك حساب؟ سجل الدخول' : 'تسجيل مدير جديد')),
    const Divider(height: 28),
    OutlinedButton.icon(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => WorkerJoinPage(home: widget.home, onStoreReady: widget.onStoreReady))), icon: const Icon(Icons.group_add), label: const Text('الانضمام إلى محل بكود العامل'))
  ])))));
}

class CreateStorePage extends StatefulWidget {
  final Widget home;
  final Future<void> Function(String, bool) onStoreReady;
  const CreateStorePage({super.key, required this.home, required this.onStoreReady});
  @override State<CreateStorePage> createState() => _CreateStorePageState();
}
class _CreateStorePageState extends State<CreateStorePage> {
  final name = TextEditingController();
  bool busy = false;
  @override void dispose() { name.dispose(); super.dispose(); }
  Future<void> create() async {
    if (name.text.trim().length < 2) return;
    setState(() => busy = true);
    try {
      final response = await Supabase.instance.client.functions.invoke('api', body: {'action':'create_store', 'store_name':name.text.trim(), 'device_name':'جهاز المدير'});
      if (response.status < 200 || response.status >= 300) throw Exception(response.data.toString());
      final data = Map<String, dynamic>.from(response.data as Map);
      await _vault.write(key:'store_id', value:data['store_id'].toString());
      await _vault.write(key:'device_token', value:data['device_token'].toString());
      await _vault.write(key:'device_id', value:data['device_id'].toString());
      await _vault.write(key:'store_role', value:'owner');
      await widget.onStoreReady(data['store_id'].toString(), true);
      if (mounted) Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => AccountGate(home: widget.home, onStoreReady: widget.onStoreReady)), (_) => false);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذر إنشاء المحل: ' + e.toString())));
    } finally { if (mounted) setState(() => busy = false); }
  }
  @override Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('إنشاء محل جديد')), body: Padding(padding: const EdgeInsets.all(20), child: Column(mainAxisSize: MainAxisSize.min, children: [
    const Text('بعد تسجيل حساب المدير، اكتب اسم المحل لإنشاء مساحة مستقلة.'),
    const SizedBox(height: 14), TextField(controller: name, decoration: const InputDecoration(labelText:'اسم المحل')),
    const SizedBox(height: 14), SizedBox(width: double.infinity, child: FilledButton(onPressed: busy ? null : create, child: busy ? const CircularProgressIndicator() : const Text('إنشاء المحل')))
  ])));
}

class WorkerJoinPage extends StatefulWidget {
  final Widget home;
  final Future<void> Function(String, bool) onStoreReady;
  const WorkerJoinPage({super.key, required this.home, required this.onStoreReady});
  @override State<WorkerJoinPage> createState() => _WorkerJoinPageState();
}
class _WorkerJoinPageState extends State<WorkerJoinPage> {
  final store = TextEditingController(), code = TextEditingController(), device = TextEditingController(text:'جهاز عامل');
  bool busy = false;
  @override void dispose() { store.dispose(); code.dispose(); device.dispose(); super.dispose(); }
  Future<void> join() async {
    if (store.text.trim().isEmpty || code.text.trim().isEmpty) return;
    setState(() => busy = true);
    try {
      final response = await Supabase.instance.client.functions.invoke('api', body: {'action':'pair_device', 'store_id':store.text.trim(), 'join_code':code.text.trim(), 'device_name':device.text.trim()});
      if (response.status < 200 || response.status >= 300) throw Exception(response.data.toString());
      final data = Map<String, dynamic>.from(response.data as Map);
      await _vault.write(key:'store_id', value:data['store_id'].toString());
      await _vault.write(key:'device_token', value:data['device_token'].toString());
      await _vault.write(key:'device_id', value:data['device_id'].toString());
      await _vault.write(key:'store_role', value:'worker');
      await widget.onStoreReady(data['store_id'].toString(), false);
      if (mounted) Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => AccountGate(home: widget.home, onStoreReady: widget.onStoreReady)), (_) => false);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذر الانضمام: ' + e.toString())));
    } finally { if (mounted) setState(() => busy = false); }
  }
  @override Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('الانضمام إلى محل')), body: Padding(padding: const EdgeInsets.all(20), child: Column(mainAxisSize: MainAxisSize.min, children: [
    const Text('اطلب من المدير رقم المحل وكود الانضمام.'),
    TextField(controller:store, decoration:const InputDecoration(labelText:'رقم المحل')),
    TextField(controller:code, decoration:const InputDecoration(labelText:'كود الانضمام')),
    TextField(controller:device, decoration:const InputDecoration(labelText:'اسم الجهاز')),
    const SizedBox(height:14), SizedBox(width:double.infinity, child:FilledButton(onPressed:busy?null:join, child:busy?const CircularProgressIndicator():const Text('انضمام')))
  ])));
}

class ManagerPage extends StatefulWidget {
  const ManagerPage({super.key});
  @override State<ManagerPage> createState()=>_ManagerPageState();
}
class _ManagerPageState extends State<ManagerPage> {
  final expiry = TextEditingController(text:'60'), uses = TextEditingController(text:'1');
  String? code, storeId;
  bool busy = false;
  String? deviceLoadError;
  List<dynamic> devices = [];
  @override void initState(){super.initState(); load();}
  @override void dispose(){expiry.dispose();uses.dispose();super.dispose();}
  Future<Map<String,dynamic>> call(Map<String,dynamic> body) async {
    final token = await _vault.read(key:'device_token');
    if (token == null) throw Exception('بيانات الجهاز غير موجودة');
    final r = await Supabase.instance.client.functions.invoke('api', body:body, headers:{'x-device-token':token});
    if (r.status < 200 || r.status >= 300) throw Exception(r.data.toString());
    return Map<String,dynamic>.from(r.data as Map);
  }
  Future<void> load() async {
    storeId = await _vault.read(key:'store_id');
    try {
      final d = await call({'action':'list_devices'});
      devices = (d['devices'] as List?) ?? [];
      deviceLoadError = null;
    } catch (e) {
      deviceLoadError = e.toString();
    }
    if (mounted) setState((){});
  }
  Future<void> makeCode() async {
    setState(()=>busy=true);
    try { final d=await call({'action':'create_join_code','expires_minutes':int.tryParse(expiry.text)??60,'max_uses':int.tryParse(uses.text)??1}); if(mounted)setState(()=>code=d['join_code']?.toString()); }
    catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(e.toString())));}
    finally{if(mounted)setState(()=>busy=false);}
  }
  Future<void> setDeviceBlocked(String id, bool blocked) async {
    if (busy) return;
    setState(()=>busy=true);
    try {
      await call({'action':blocked?'revoke_device':'restore_device','device_id':id});
      await load();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(blocked?'تم حظر الجهاز':'تم رفع الحظر عن الجهاز')));
    } catch(e) {
      if(mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(blocked?'تعذر حظر الجهاز: $e':'تعذر رفع الحظر: $e')));
    } finally {
      if(mounted) setState(()=>busy=false);
    }
  }
  @override Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:const Text('إدارة المحل والعمال')),body:ListView(padding:const EdgeInsets.all(16),children:[
    const Text('رقم المحل',style:TextStyle(fontWeight:FontWeight.bold)),SelectableText(storeId??'جارٍ التحميل...'),
    const Divider(),const Text('إنشاء كود انضمام',style:TextStyle(fontWeight:FontWeight.bold)),
    TextField(controller:expiry,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'مدة الصلاحية بالدقائق')),
    TextField(controller:uses,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'عدد مرات الاستخدام')),
    const SizedBox(height:10),FilledButton(onPressed:busy?null:makeCode,child:const Text('إنشاء كود')),
    if(code!=null) Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(children:[const Text('كود الانضمام'),SelectableText(code!,style:const TextStyle(fontSize:24,fontWeight:FontWeight.bold)),TextButton.icon(onPressed:()=>Clipboard.setData(ClipboardData(text:'رقم المحل: '+(storeId??'')+'\\nالكود: '+(code??''))),icon:const Icon(Icons.copy),label:const Text('نسخ بيانات الانضمام'))]))),
    const Divider(),const Text('الأجهزة المرتبطة',style:TextStyle(fontWeight:FontWeight.bold)),
    if(deviceLoadError!=null) ListTile(title:const Text('تعذر تحميل الأجهزة'),subtitle:Text(deviceLoadError!),trailing:IconButton(onPressed:load,icon:const Icon(Icons.refresh))),
    ...devices.map((item){final d=Map<String,dynamic>.from(item as Map);final revoked=d['revoked_at']!=null;return ListTile(title:Text(d['device_name']?.toString()??'جهاز'),subtitle:Text(revoked?'محظور':(d['role']=='owner'?'مدير':'عامل')),trailing:d['role']=='owner'?null:IconButton(onPressed:busy?null:()=>setDeviceBlocked(d['id'].toString(),!revoked),tooltip:revoked?'رفع الحظر':'حظر الجهاز',icon:Icon(revoked?Icons.lock_open:Icons.block,color:revoked?Colors.green:Colors.red)));})
  ]));
}
