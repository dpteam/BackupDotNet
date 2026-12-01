using System;

namespace BackupDotNet.Core;

/// <summary>
/// Порог свежести: сколько часов копия может не обновляться, прежде чем
/// задание станет FAIL.
///
/// Зачем отдельный класс: порог искался только в политике компании, а задания
/// бывают разные — суточные, недельные, «раз в месяц». У компании с недельным
/// бэкапом порог 26 ч давал FAIL шесть дней из семи, и настоящую поломку было
/// не отличить от нормального расписания.
///
/// Порог ищется по цепочке «источник → политика компании». Частота опроса
/// (intervalMinutes) в расчёт не берётся: это то, как часто мы смотрим,
/// а не то, как часто делается копия.
/// </summary>
public static class Freshness
{
	/// <summary>Часы, после которых копия считается устаревшей.</summary>
	public static int ThresholdHours(Policy policy, Source source)
	{
		if (source != null)
		{
			// Явно заданный порог источника: «это задание недельное».
			int own = source.GetInt("freshnessHours", 0);
			if (own > 0)
			{
				return own;
			}
			// Порог, который уже есть у коллекторов: не спорим с ними.
			int age = source.GetInt("maxAgeHours", 0);
			if (age > 0)
			{
				return age;
			}
			int lastRun = source.GetInt("maxLastRunAgeHours", 0);
			if (lastRun > 0)
			{
				return lastRun;
			}
		}
		if (policy == null)
		{
			return 26;
		}
		if (string.Equals(policy.FreshnessMode, "weekly", StringComparison.OrdinalIgnoreCase))
		{
			return Math.Max(policy.FreshnessHoursWeekly, policy.FreshnessHours);
		}
		return policy.FreshnessHours;
	}

	/// <summary>Порог с запасом на «опоздание на час». 0% — ровно порог.</summary>
	public static int EffectiveHours(Policy policy, Source source)
	{
		int hours = ThresholdHours(policy, source);
		if (policy == null || policy.FreshnessTolerancePercent <= 0)
		{
			return hours;
		}
		return (int)Math.Round((double)hours * (100 + policy.FreshnessTolerancePercent) / 100.0);
	}

	/// <summary>Возраст копии по-человечески: часы до двух суток, дальше дни.</summary>
	public static string AgeText(double ageHours)
	{
		if (ageHours < 0.0)
		{
			ageHours = 0.0;
		}
		return ((ageHours >= 48.0) ? $"{ageHours / 24.0:0} дн назад" : $"{ageHours:0.#} ч назад");
	}

	/// <summary>
	/// Одна фраза на весь FAIL по свежести. Раньше возраст дописывался к тексту
	/// коллектора, и в строке оказывалось два «последних успеха» в разных
	/// единицах: «последний файл 38,7 ч назад | последний успех: 38,7 ч назад».
	/// </summary>
	public static string FailMessage(string collectorMessage, double ageHours, int thresholdHours)
	{
		string reason = "устарел: " + AgeText(ageHours) + " (порог " + thresholdHours + " ч)";
		// Текст коллектора оставляем, только если он говорит о другом —
		// «ошибка: ...», «каталог недоступен» и т. п.
		if (string.IsNullOrEmpty(collectorMessage) ||
			collectorMessage.IndexOf("назад", StringComparison.Ordinal) >= 0)
		{
			return reason;
		}
		return reason + " | " + collectorMessage;
	}
}
