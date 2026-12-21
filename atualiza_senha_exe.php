<?php require_once __DIR__ . '/mysql_compat.php';

$senha = $_POST["chave"];
$senhan = $_POST["chaveo_nova"];
$ra = $_POST["ra"];

$conexao = mysql_connect("localhost","root","");
$db = mysql_select_db("avalia_ol",$conexao);
$sql = "UPDATE aluno SET senha='$senha' WHERE ra='$ra'";
$resultado = mysql_query($sql) or die ("Não foi possível realizar a alteração da senha");

echo "<h1>Senha alterada com sucesso!</h1>";

mysql_close($conexao);

?>
