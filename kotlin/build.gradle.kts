import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import java.time.LocalDate

plugins {
    kotlin("jvm") version "2.5.0"
    application
}

group = "com.landenlabs"
// Single version for every port lives in ../VERSION
version = rootDir.resolve("../VERSION").readText().trim()

repositories {
    mavenCentral()
}

dependencies {
    testImplementation(kotlin("test"))
}

// Build with any modern JDK, run on Java 17+.
java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
        freeCompilerArgs.add("-Xjdk-release=17")
        allWarningsAsErrors.set(true)
    }
}

application {
    mainClass.set("com.landenlabs.inlinehtmlimages.MainKt")
    applicationName = "inlinehtmlimages"
    // Headless: no macOS Dock icon / no display needed for java.awt image code.
    applicationDefaultJvmArgs = listOf("-Djava.awt.headless=true")
}

tasks.processResources {
    val props = mapOf("version" to project.version.toString(), "buildDate" to LocalDate.now().toString())
    inputs.properties(props)
    filesMatching("**/version.properties") { expand(props) }
}

tasks.test {
    useJUnitPlatform()
    systemProperty("java.awt.headless", "true")
}
