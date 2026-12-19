<?php
declare(strict_types=1);

/* Web站擎 phpMyAdmin 配置 */
$cfg['blowfish_secret'] = '0123456789abcdef0123456789abcdef';

$i = 0;
$i++;
$cfg['Servers'][$i]['auth_type'] = 'cookie';
$cfg['Servers'][$i]['host'] = 'localhost';
$cfg['Servers'][$i]['connect_type'] = 'socket';
$cfg['Servers'][$i]['compress'] = false;
$cfg['Servers'][$i]['AllowNoPassword'] = true;

/* phpMyAdmin 配置存储（高级功能，使用当前登录用户权限访问） */
$cfg['Servers'][$i]['pmadb'] = 'phpmyadmin';

$cfg['TempDir'] = '/tmp';
