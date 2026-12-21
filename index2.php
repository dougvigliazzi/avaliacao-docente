<?xml version="1.0" ?>

<!DOCTYPE wml PUBLIC "-//WAPFORUM//DTD WML 1.2//EN" 
    "http://www.wapforum.org/DTD/wml12.dtd"> 
<wml>
    <card title="Welcome">
        <p align="center">
 <?php require_once __DIR__ . '/mysql_compat.php'; 
//registro de session
 session_start();
// $_SESSION['nome_s'] = $nome_s ?? null;
// $_SESSION['ra_s'] = $ra_s ?? null;
  
 
$name_session=$_POST["ra"];
$pass_session=$_POST["chave"];

//$dbname="notas";
$nome=$name_session;
// $senha=$pass_session;

// $conntemp=mysql_connect("localhost","root","");
// mysql_select_db($dbname,$conntemp);

// $sqltemp="select * from aluno where ra LIKE '$nome'";

// $rstemp=$rstemp_query=mysql_query(($sqltemp),$conntemp);
// $rstemp=mysql_fetch_array($rstemp_query);
// if (($rstemp==0))
// {
// echo "  $nome ,   você não é um usuário cadastrado em nosso SISTEMA!
 // Tente <do href='login.wml'>Conectar-se</a> novamente como um usuário válido! ";

// exit();
//}  
?>
            Please enter a valid password.
<br/>
<?php
if ($rstemp["senha"]==$senha){
$name_session=$nome;
$pass_session=$senha;
$ip_session=$_SERVER['REMOTE_ADDR'];
$SID=session_id();
echo "<b> Você é: $rstemp['nome'];
echo " - R.A.: $nome";
echo " - Seu IP está sendo registrado como: $ip_session";   ?>
            <br/>

        </p>
    </card>
</wml>
