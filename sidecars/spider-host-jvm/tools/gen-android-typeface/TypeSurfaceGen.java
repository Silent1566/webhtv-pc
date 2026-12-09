import java.io.*;
import java.lang.reflect.*;
import java.net.*;
import java.nio.file.*;
import java.util.*;

/**
 * 生成「Android 类型面」垫片源码（类型层次 + 构造器 + 抽象方法的如实失败实现）。
 *
 * <p>为什么需要：Android 站源 jar 里的类在 JVM 上要过校验器，它们引用的每个 android 类型
 * 都必须可解析；而桌面端没有 Android UI。这里生成的不是「UI 实现」，而是**类型面**：
 * 类能加载、能实例化，任何真实的 UI 调用抛 UnsupportedOperationException。
 *
 * <p>闭包三类：payload 直接引用的类型、它们的父类/接口、以及为它们补的抽象方法签名与
 * 构造器签名里出现的类型。
 */
public class TypeSurfaceGen {
  static final String UI_NOTE = "Android UI/系统服务在桌面端不存在";

  static Set<String> PRESENT = new TreeSet<>();
  static Set<String> WANTED = new TreeSet<>();
  static URLClassLoader AJ;
  static URLClassLoader BASE;

  public static void main(String[] a) throws Exception {
    Path out = Path.of(a[0]);
    Path refsFile = Path.of(a[1]);
    Path androidJar = Path.of(a[2]);
    Path baseClasses = Path.of(a[3]);
    AJ = new URLClassLoader(new URL[]{ androidJar.toUri().toURL() }, null);
    BASE = new URLClassLoader(new URL[]{ baseClasses.toUri().toURL() }, null);
    try (var s = Files.walk(baseClasses)) {
      s.filter(p -> p.toString().endsWith(".class")).forEach(p -> {
        String rel = baseClasses.relativize(p).toString();
        PRESENT.add(rel.substring(0, rel.length() - 6));
      });
    }
    Deque<String> queue = new ArrayDeque<>(Files.readAllLines(refsFile));
    while (!queue.isEmpty()) {
      String bin = queue.poll();
      if (PRESENT.contains(bin) || !bin.startsWith("android/")) continue;
      if (!WANTED.add(bin)) continue;
      Class<?> c;
      try { c = Class.forName(bin.replace('/', '.'), false, AJ); } catch (Throwable e) { WANTED.remove(bin); continue; }
      pushSupertypes(c, queue);
      if (!c.isInterface()) {
        for (Method m : unimplementedAbstract(c)) pushTypes(Arrays.asList(m.getReturnType()), Arrays.asList(m.getParameterTypes()), queue);
        for (Constructor<?> k : ctors(c)) pushTypes(List.of(), Arrays.asList(k.getParameterTypes()), queue);
      }
    }
    int made = 0;
    for (String bin : WANTED) {
      Class<?> c;
      try { c = Class.forName(bin.replace('/', '.'), false, AJ); } catch (Throwable e) { continue; }
      if (emit(out, bin, c)) made++;
    }
    System.out.println("needed=" + WANTED.size() + " emitted=" + made);
  }

  static void pushSupertypes(Class<?> c, Deque<String> queue) {
    if (c.getSuperclass() != null) {
      String sp = c.getSuperclass().getName().replace('.', '/');
      if (sp.startsWith("android/")) queue.add(sp);
    }
    for (Class<?> i : c.getInterfaces()) {
      String ip = i.getName().replace('.', '/');
      if (ip.startsWith("android/")) queue.add(ip);
    }
  }

  static void pushTypes(List<Class<?>> rets, List<Class<?>> params, Deque<String> queue) {
    List<Class<?>> all = new ArrayList<>(rets);
    all.addAll(params);
    for (Class<?> t : all) {
      if (t == null) continue;
      while (t.isArray()) t = t.getComponentType();
      if (t.isPrimitive()) continue;
      String tb = t.getName().replace('.', '/');
      if (tb.startsWith("android/")) queue.add(tb);
    }
  }

  static List<Constructor<?>> ctors(Class<?> c) {
    List<Constructor<?>> list = new ArrayList<>();
    for (Constructor<?> k : c.getDeclaredConstructors()) {
      int mod = k.getModifiers();
      if (Modifier.isPublic(mod) || Modifier.isProtected(mod)) list.add(k);
    }
    return list;
  }

  static boolean emit(Path out, String bin, Class<?> c) throws IOException {
    String pkg = bin.contains("/") ? bin.substring(0, bin.lastIndexOf('/')).replace('/', '.') : "";
    String simple = bin.substring(bin.lastIndexOf('/') + 1);
    boolean isIface = c.isInterface();
    List<String> sup = new ArrayList<>();
    List<String> ifaces = new ArrayList<>();
    if (!isIface && c.getSuperclass() != null) {
      String sp = c.getSuperclass().getName().replace('.', '/');
      if (sp.startsWith("android/")) sup.add(ref(sp));
    }
    for (Class<?> i : c.getInterfaces()) {
      String ip = i.getName().replace('.', '/');
      if (ip.startsWith("android/")) ifaces.add(ref(ip));
    }
    List<Method> unimplemented = isIface ? List.of() : unimplementedAbstract(c);
    boolean concrete = !isIface;
    for (Method m : unimplemented) if (!expressible(m)) { concrete = false; break; }
    StringBuilder sb = new StringBuilder();
    if (!pkg.isEmpty()) sb.append("package ").append(pkg).append(";\n\n");
    sb.append("/**\n * Android 类型面垫片（自动生成，勿手改）：类型层次 + 构造器 + 抽象方法的如实失败实现。\n")
      .append(" * 桌面端没有 Android UI/系统服务，真实调用一律抛 UnsupportedOperationException。\n */\n");
    sb.append(isIface ? "public interface " : (concrete ? "public class " : "public abstract class ")).append(simple);
    if (!sup.isEmpty()) sb.append(" extends ").append(String.join(", ", sup));
    if (!ifaces.isEmpty()) sb.append(isIface && sup.isEmpty() ? " extends " : " implements ").append(String.join(", ", ifaces));
    sb.append(" {\n");
    if (!isIface) {
      Set<String> seen = new TreeSet<>();
      for (String text : ctorLines(simple, c)) if (seen.add(text)) sb.append(text);
      if (seen.isEmpty()) sb.append("    protected ").append(simple).append("() {}\n");
      if (concrete) {
        seen.clear();
        for (Method m : unimplemented) {
          String text = overrideOf(simple, m);
          if (seen.add(text)) sb.append(text);
        }
      }
    }
    sb.append("}\n");
    Path dir = out.resolve(pkg.replace('.', '/'));
    Files.createDirectories(dir);
    Files.writeString(dir.resolve(simple + ".java"), sb.toString());
    return true;
  }

  /** 构造器镜像真实类的公开/受保护构造器，透传参数给同形的父类构造器。 */
  static List<String> ctorLines(String simple, Class<?> c) {
    List<String> lines = new ArrayList<>();
    Class<?> p = c.getSuperclass();
    boolean parentAndroid = p != null && p.getName().startsWith("android.");
    List<Constructor<?>> parentCtors = parentAndroid ? ctors(p) : List.of();
    for (Constructor<?> k : ctors(c)) {
      Class<?>[] ps = k.getParameterTypes();
      StringBuilder sig = new StringBuilder("    public ").append(simple).append('(');
      boolean ok = true;
      for (int i = 0; i < ps.length; i++) {
        if (i > 0) sig.append(", ");
        String tn = typeName(ps[i]);
        if (tn == null) { ok = false; break; }
        sig.append(tn).append(" p").append(i);
      }
      if (!ok) continue;
      sig.append(')').append(bodyFor(ps, parentAndroid, parentCtors, p));
      lines.add(sig.toString() + "\n");
    }
    return lines;
  }

  static String bodyFor(Class<?>[] ps, boolean parentAndroid, List<Constructor<?>> parentCtors, Class<?> parent) {
    if (parent == null || parent == Object.class) return " {}";
    if (!parentAndroid) {
      // 父类是 JDK 类型（Exception/Enum/…）：源码里不写 extends，构造器直接停在这里。
      return " {}";
    }
    // 父类有完全同形的构造器 -> 透传
    for (Constructor<?> k : parentCtors) {
      if (Arrays.equals(k.getParameterTypes(), ps)) {
        StringBuilder call = new StringBuilder(" { super(");
        for (int i = 0; i < ps.length; i++) {
          if (i > 0) call.append(", ");
          call.append('p').append(i);
        }
        return call.append("); }").toString();
      }
    }
    // 否则退到父类无参，或父类第一个可表达的构造器（按默认值填）
    for (Constructor<?> k : parentCtors) {
      if (k.getParameterCount() == 0) return " { super(); }";
    }
    for (Constructor<?> k : parentCtors) {
      Class<?>[] qs = k.getParameterTypes();
      StringBuilder call = new StringBuilder(" { super(");
      boolean ok = true;
      for (int i = 0; i < qs.length; i++) {
        if (i > 0) call.append(", ");
        if (typeName(qs[i]) == null) { ok = false; break; }
        call.append(defaultFor(qs[i]));
      }
      if (!ok) continue;
      return call.append("); }").toString();
    }
    return " {}";
  }

  static List<Method> unimplementedAbstract(Class<?> c) {
    Map<String, Method> need = new LinkedHashMap<>();
    for (Class<?> k = c; k != null && k != Object.class; k = k.getSuperclass()) {
      if (!k.getName().startsWith("android.")) break;
      for (Method m : k.getDeclaredMethods()) {
        if (!Modifier.isAbstract(m.getModifiers())) continue;
        need.putIfAbsent(key(m), m);
      }
    }
    Deque<Class<?>> ifaces = new ArrayDeque<>();
    for (Class<?> k = c; k != null && k != Object.class; k = k.getSuperclass()) {
      for (Class<?> i : k.getInterfaces()) ifaces.add(i);
      for (Class<?> i : c.getInterfaces()) ifaces.add(i);
    }
    while (!ifaces.isEmpty()) {
      Class<?> i = ifaces.poll();
      for (Method m : i.getDeclaredMethods()) {
        if (m.isDefault() || Modifier.isStatic(m.getModifiers())) continue;
        need.putIfAbsent(key(m), m);
      }
      for (Class<?> j : i.getInterfaces()) ifaces.add(j);
    }
    return new ArrayList<>(need.values());
  }

  static String key(Method m) {
    StringBuilder sb = new StringBuilder(m.getName()).append('(');
    for (Class<?> p : m.getParameterTypes()) sb.append(p.getName()).append(',');
    return sb.append(')').toString();
  }

  static boolean expressible(Method m) {
    if (typeName(m.getReturnType()) == null) return false;
    for (Class<?> p : m.getParameterTypes()) if (typeName(p) == null) return false;
    return true;
  }

  static String overrideOf(String simple, Method m) {
    String vis = Modifier.isProtected(m.getModifiers()) ? "protected " : "public ";
    StringBuilder sb = new StringBuilder("    ").append(vis);
    sb.append(typeName(m.getReturnType())).append(' ').append(m.getName()).append('(');
    Class<?>[] ps = m.getParameterTypes();
    for (int i = 0; i < ps.length; i++) {
      if (i > 0) sb.append(", ");
      sb.append(typeName(ps[i])).append(" p").append(i);
    }
    sb.append(") { throw new UnsupportedOperationException(\"")
      .append(UI_NOTE).append("：").append(simple).append('#').append(m.getName())
      .append("\"); }\n");
    return sb.toString();
  }

  static String ref(String bin) {
    String dotted = bin.replace('/', '.');
    if (PRESENT.contains(bin) && isMemberClass(bin)) return dotted.replace('$', '.');
    return dotted;
  }

  static boolean isMemberClass(String bin) {
    try { return Class.forName(bin.replace('/', '.'), false, BASE).getEnclosingClass() != null; }
    catch (Throwable e) { return false; }
  }

  static String typeName(Class<?> c) {
    if (c.isArray()) { String t = typeName(c.getComponentType()); return t == null ? null : t + "[]"; }
    if (c.isPrimitive()) return c.getName();
    String n = c.getName();
    if (n.startsWith("java.")) return n;
    if (n.startsWith("android.")) return ref(n.replace('.', '/'));
    return null;
  }

  static String defaultFor(Class<?> c) {
    if (!c.isPrimitive()) return "null";
    if (c == boolean.class) return "false";
    if (c == char.class) return "'\\0'";
    if (c == byte.class) return "(byte) 0";
    if (c == short.class) return "(short) 0";
    if (c == int.class) return "0";
    if (c == long.class) return "0L";
    if (c == float.class) return "0f";
    return "0d";
  }
}
