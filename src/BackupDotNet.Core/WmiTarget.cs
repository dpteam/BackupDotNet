using System;
using System.Management;

namespace BackupDotNet.Core;

/// <summary>
/// Куда идти за WMI: эта машина или удалённый хост с учётными данными.
///
/// Зачем отдельный тип: раньше scope собирался как <c>"\\\\.\\" + ns</c> прямо
/// в <see cref="Hw.Query"/>, то есть жёстко на локальную машину. Из-за этого
/// Hyper-V можно было смотреть только там, где стоит агент, а добавить
/// отдельный сервер Hyper-V (как ESXi) было нельзя.
/// </summary>
public sealed class WmiTarget
{
	/// <summary>Хост. Пусто, «.», «localhost» или имя этой машины — локально.</summary>
	public string Host = "";

	public string User = "";

	public string Password = "";

	public int TimeoutSeconds = 40;

	/// <summary>Короткое имя цели, определяется один раз (нужно для фильтров).</summary>
	public string ResolvedName = "";

	private readonly object _sync = new object();

	/// <summary>
	/// Работаем с этой же машиной. Сравниваем без домена: пользователь может
	/// ввести «srv01», «SRV01.domain.local» — оба варианта означают одно и то же.
	/// </summary>
	public bool IsLocal
	{
		get
		{
			if (string.IsNullOrWhiteSpace(Host))
			{
				return true;
			}
			string h = Host.Trim();
			if (h == "." || string.Equals(h, "localhost", StringComparison.OrdinalIgnoreCase))
			{
				return true;
			}
			string shortName = h;
			int dot = shortName.IndexOf('.');
			if (dot > 0)
			{
				shortName = shortName.Substring(0, dot);
			}
			return string.Equals(shortName, Environment.MachineName, StringComparison.OrdinalIgnoreCase);
		}
	}

	/// <summary>Как цель называть в сообщениях: имя хоста или «эта машина».</summary>
	public string Label
	{
		get
		{
			if (IsLocal)
			{
				return "эта машина";
			}
			return (ResolvedName.Length > 0) ? ResolvedName : Host;
		}
	}

	public static WmiTarget Local()
	{
		return new WmiTarget();
	}

	/// <summary>
	/// Приводит логин к виду, который понимает WMI.
	///
	/// Если домен не указан («admin», «svc-monitor»), считаем учётную запись
	/// локальной для целевого сервера и подставляем «.\» — иначе Windows
	/// пытается проверить её в текущем домене и получает отказ. Ввести «.\admin»
	/// или «DOMAIN\admin» по-прежнему можно явно.
	/// </summary>
	public static string NormalizeUser(string user)
	{
		if (string.IsNullOrWhiteSpace(user))
		{
			return "";
		}
		string u = user.Trim();
		// Уже с доменом или локальной приставкой, либо UPN (user@domain).
		if (u.IndexOf('\\') >= 0 || u.IndexOf('@') >= 0)
		{
			return u;
		}
		return ".\\" + u;
	}

	/// <summary>
	/// Scope для указанного пространства имён. Не кэшируем: соединение
	/// привязано к сессии DCOM, а коллектор вызывается из разных потоков.
	/// Стоимость создания невелика по сравнению с самим запросом по сети.
	/// </summary>
	public ManagementScope Scope(string ns)
	{
		string path;
		ConnectionOptions options = null;
		if (IsLocal)
		{
			path = "\\\\.\\" + ns;
		}
		else
		{
			path = "\\\\" + Host.Trim() + "\\" + ns;
			options = new ConnectionOptions();
			options.Impersonation = ImpersonationLevel.Impersonate;
			options.Authentication = AuthenticationLevel.PacketPrivacy;
			options.EnablePrivileges = true;
			options.Timeout = TimeSpan.FromSeconds(Math.Max(5, TimeoutSeconds));
			if (!string.IsNullOrEmpty(User))
			{
				options.Username = NormalizeUser(User);
				options.Password = Password ?? "";
			}
		}
		ManagementScope scope = new ManagementScope(path, options);
		scope.Options.Timeout = TimeSpan.FromSeconds(Math.Max(5, TimeoutSeconds));
		return scope;
	}

	/// <summary>
	/// Короткое имя удалённого хоста. Нужно, чтобы отличить саму ВМ от записи
	/// хоста в <c>Msvm_ComputerSystem</c>: там хост называется так же, как
	/// машина, но на удалённом сервере локальное имя не подходит.
	/// </summary>
	public string ResolveName()
	{
		lock (_sync)
		{
			if (ResolvedName.Length > 0)
			{
				return ResolvedName;
			}
			string name = "";
			try
			{
				ManagementObjectCollection cs = Hw.Query("root\\cimv2", "SELECT Name FROM Win32_ComputerSystem", this);
				if (cs != null)
				{
					foreach (ManagementBaseObject o in cs)
					{
						using (o)
						{
							name = Hw.Prop(o, "Name");
							break;
						}
					}
				}
			}
			catch (Exception ex)
			{
				Log.Debug("WMI имя цели " + Host + ": " + ex.Message);
			}
			if (name.Length == 0)
			{
				// Не смогли спросить — берём то, что ввёл человек, без домена.
				name = Host.Trim();
				int dot = name.IndexOf('.');
				if (dot > 0)
				{
					name = name.Substring(0, dot);
				}
			}
			ResolvedName = name;
			return ResolvedName;
		}
	}
}
