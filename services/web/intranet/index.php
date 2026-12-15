<!DOCTYPE html>
<html lang="es">
<head>
    <meta charset="UTF-8">
    <title>Intranet - Networking Linux</title>
</head>
<body>
    <h1>Intranet Networking Linux</h1>
    <nav>
        <a href="/empleados/">Empleados</a> |
        <a href="/reportes/">Reportes</a>
    </nav>
    <?php
        include 'db_connect.php';
        $result = $conn->query("SELECT * FROM usuarios LIMIT 5");
        while($row = $result->fetch_assoc()) {
            echo "<p>" . $row['nombre'] . "</p>";
        }
    ?>
</body>
</html>
