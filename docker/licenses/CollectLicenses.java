import java.io.IOException;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URI;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Properties;
import java.util.TreeMap;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Collectors;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import java.util.zip.ZipInputStream;

/**
 * Collects the license and notice files of all Java libraries in the JAR file of OpenRailRouting.
 *
 * They get lost when the libraries are merged into a single JAR file, therefore they are read from
 * the original files on Maven Central. Fails if the license of a library is unknown, or if the
 * library contains no license text and there is none in the directory TEXTS either.
 *
 * Usage: java CollectLicenses.java JAR DEPENDENCY_LIST EXTRA_LIST TEXTS OUTPUT
 */
public class CollectLicenses {
    private static final String CENTRAL = "https://repo1.maven.org/maven2/";
    private static final Pattern POM_PROPERTIES = Pattern.compile("META-INF/maven/([^/]+)/([^/]+)/pom.properties");
    private static final Pattern LICENSE_FILE = Pattern.compile(
            "(META-INF/|META-INF/licenses?/.*|META-INF/legal/.*|legal/|licenses/)?[^/]*(licen[sc]e|notice|copying|copyright|about\\.html|AL2\\.0|LGPL2\\.1)[^/]*",
            Pattern.CASE_INSENSITIVE);
    private static final Map<String, String> POMS = new HashMap<>();

    record Library(String group, String artifact, String version) {
        String path() {
            return CENTRAL + group.replace('.', '/') + "/" + artifact + "/" + version + "/";
        }

        String file(String suffix) {
            return path() + artifact + "-" + version + suffix;
        }
    }

    public static void main(String[] args) throws Exception {
        Path texts = Path.of(args[3]);
        Path output = Path.of(args[4]);
        Map<String, Library> libraries = new TreeMap<>();

        // Libraries which do not contain metadata of Maven, then resolved dependencies, then the content of the JAR file
        for (String line : Files.readAllLines(Path.of(args[2]))) {
            if (!line.isBlank() && !line.startsWith("#")) {
                String[] parts = line.trim().split(":");
                add(libraries, new Library(parts[0], parts[1], parts[2]));
            }
        }
        for (String line : Files.readAllLines(Path.of(args[1]))) {
            Matcher matcher = Pattern.compile("^\\s+([^:\\s]+):([^:]+):jar:([^:]+):(compile|runtime).*").matcher(line);
            if (matcher.matches()) {
                add(libraries, new Library(matcher.group(1), matcher.group(2), matcher.group(3)));
            }
        }
        try (ZipFile jar = new ZipFile(args[0])) {
            for (ZipEntry entry : jar.stream().toList()) {
                if (POM_PROPERTIES.matcher(entry.getName()).matches()) {
                    Properties properties = new Properties();
                    try (InputStream in = jar.getInputStream(entry)) {
                        properties.load(in);
                    }
                    add(libraries, new Library(properties.getProperty("groupId"), properties.getProperty("artifactId"),
                            properties.getProperty("version")));
                }
            }
        }

        List<String> problems = new ArrayList<>();
        StringBuilder index = new StringBuilder("""
                # Java libraries in /app/openrailrouting.jar

                The license and notice files of each library are in the directory with its name. Libraries without own
                files are licensed under the Apache License 2.0, see ../LICENSE.txt.

                The source code of each library is available at the given address, in the file ending with -sources.jar
                or in the repository named in the file ending with .pom.

                | Library | Version | License | Source code |
                | --- | --- | --- | --- |
                """);
        for (Library library : libraries.values()) {
            String license = license(library);
            Path directory = output.resolve(library.artifact());
            int files = extract(library, directory);
            Path text = texts.resolve(library.artifact() + ".txt");
            if (Files.exists(text)) {
                Files.createDirectories(directory);
                Files.copy(text, directory.resolve("LICENSE-" + library.artifact() + ".txt"));
                files++;
            }
            boolean apacheOnly = license.matches("(?i)[^+]*apache[^+]*");
            if (license.isEmpty() && Files.exists(text)) {
                license = "see license file";
            }
            if (license.isEmpty()) {
                problems.add("unknown license: " + library);
            } else if (files == 0 && !apacheOnly) {
                problems.add("no license text: " + library + " " + license);
            }
            index.append("| %s:%s | %s | %s | %s |%n".formatted(library.group(), library.artifact(), library.version(),
                    license, library.path()));
        }
        Files.createDirectories(output);
        Files.writeString(output.resolve("INDEX.md"), index);
        System.out.println("Collected the licenses of " + libraries.size() + " Java libraries");
        if (!problems.isEmpty()) {
            problems.forEach(System.err::println);
            System.err.println("Add the missing texts as docker/licenses/java/<artifact>.txt");
            System.exit(1);
        }
    }

    private static void add(Map<String, Library> libraries, Library library) {
        // Licensed like this project, and not available on Maven Central
        if (!library.group().equals("com.graphhopper") && !library.group().equals("de.geofabrik")) {
            libraries.put(library.group() + ":" + library.artifact(), library);
        }
    }

    /** Copies the license files of the library and returns their number. */
    private static int extract(Library library, Path directory) throws Exception {
        byte[] content = download(library.file(".jar"));
        int files = 0;
        try (ZipInputStream zip = new ZipInputStream(new java.io.ByteArrayInputStream(content))) {
            for (ZipEntry entry = zip.getNextEntry(); entry != null; entry = zip.getNextEntry()) {
                if (!entry.isDirectory() && !entry.getName().endsWith(".class")
                        && LICENSE_FILE.matcher(entry.getName()).matches()) {
                    Files.createDirectories(directory);
                    String name = entry.getName().replaceFirst("^META-INF/", "").replace('/', '_');
                    Files.write(directory.resolve(name), zip.readAllBytes());
                    files++;
                }
            }
        }
        return files;
    }

    /** Reads the licenses from the POM file, or from its parents. */
    private static String license(Library library) throws Exception {
        Library current = library;
        for (int i = 0; i < 8; i++) {
            String pom = pom(current).replaceAll("(?s)<!--.*?-->", "");
            Matcher licenses = Pattern.compile("(?s)<licenses>(.*?)</licenses>").matcher(pom);
            if (licenses.find()) {
                return Pattern.compile("(?s)<name>(.*?)</name>").matcher(licenses.group(1)).results()
                        .map(result -> result.group(1).trim().replaceAll("\\s+", " "))
                        .collect(Collectors.joining(" + "));
            }
            Matcher parent = Pattern.compile("(?s)<parent>(.*?)</parent>").matcher(pom);
            if (!parent.find()) {
                return "";
            }
            current = new Library(tag(parent.group(1), "groupId"), tag(parent.group(1), "artifactId"),
                    tag(parent.group(1), "version"));
        }
        return "";
    }

    private static String tag(String xml, String name) {
        Matcher matcher = Pattern.compile("<" + name + ">\\s*(.*?)\\s*</" + name + ">").matcher(xml);
        return matcher.find() ? matcher.group(1) : "";
    }

    private static String pom(Library library) throws Exception {
        String url = library.file(".pom");
        if (!POMS.containsKey(url)) {
            POMS.put(url, new String(download(url), java.nio.charset.StandardCharsets.UTF_8));
        }
        return POMS.get(url);
    }

    private static byte[] download(String url) throws Exception {
        for (int attempt = 1;; attempt++) {
            try {
                HttpURLConnection connection = (HttpURLConnection) URI.create(url).toURL().openConnection();
                connection.setConnectTimeout(20_000);
                connection.setReadTimeout(60_000);
                try (InputStream in = connection.getInputStream()) {
                    return in.readAllBytes();
                }
            } catch (java.io.FileNotFoundException e) {
                throw e;
            } catch (IOException e) {
                if (attempt == 5) {
                    throw e;
                }
                Thread.sleep(attempt * 3000L);
            }
        }
    }
}
