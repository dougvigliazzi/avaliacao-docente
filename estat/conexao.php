<?php require_once __DIR__ . '/../mysql_compat.php';
$conexao=mysql_connect("localhost","internet","qxrb7m9") or die ("Configuração de Banco de Dados Incorreta!");
$db=mysql_select_db("av_docente",$conexao);

?>
